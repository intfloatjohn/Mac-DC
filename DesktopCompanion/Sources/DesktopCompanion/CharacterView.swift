import AppKit
import MetalKit

/// Transparent Metal view that renders a character (Spine or Live2D) and lets the user drag/poke it.
final class CharacterView: MTKView, MTKViewDelegate, CharacterHost {
    let renderer: CharacterRenderer
    let director: CompanionRig
    var onDragStart: (() -> Void)?
    private var lastTime = CACurrentMediaTime()
    private var downPoint: NSPoint = .zero
    private var dragOffset: NSPoint = .zero
    private var dragged = false

    init(kit: CharacterKit, size: NSSize, fitSize: NSSize) {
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
        r.framing.fitSize = fitSize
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
        (window as? CompanionWindow)?.motionTick(dt)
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

    // MARK: Touch gestures
    // Tap = touch a body part. On the head: press and hold = pat, quick back-and-forth swipes = rub.
    // Dragging anywhere moves her (on the head only after a clear one-way movement, so rubbing doesn't drag).

    var onTouch: ((BodyPart) -> Void)?
    var onPet: (() -> Void)?
    var onRub: (() -> Void)?

    private enum Gesture { case undecided, drag, pet, rub }
    private var gesture = Gesture.undecided
    private var downPart: BodyPart = .chest
    private var holdTimer: Timer?
    private var extremeX: CGFloat = 0
    private var swingDirection: CGFloat = 0
    private var swings = 0
    private var downTime = Date()
    private var lastPoint: NSPoint = .zero

    /// Screen position of a mouse event (not the global cursor, so replayed events work too).
    private func screenPoint(_ event: NSEvent) -> NSPoint {
        window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
    }

    override func mouseDown(with event: NSEvent) {
        if let w = window as? CompanionWindow, w.isFalling { w.cancelFall() }   // caught mid-air
        downPoint = screenPoint(event)
        lastPoint = downPoint
        dragOffset = event.locationInWindow
        dragged = false
        gesture = .undecided
        swings = 0; swingDirection = 0; extremeX = downPoint.x
        downTime = Date()
        let viewPoint = convert(event.locationInWindow, from: nil)
        if let target = renderer.touchTarget(viewPoint: viewPoint, viewSize: bounds.size) {
            downPart = BodyPart.classify(name: target.name, point: target.point, figure: director.figureRect)
        } else {
            downPart = .chest
        }
        holdTimer?.invalidate()
        if downPart == .head {
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.gesture == .undecided else { return }
                    let p = self.lastPoint
                    if hypot(p.x - self.downPoint.x, p.y - self.downPoint.y) < 8 { self.gesture = .pet; self.onPet?() }
                }
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window else { return }
        let p = screenPoint(event)
        lastPoint = p
        let moved = hypot(p.x - downPoint.x, p.y - downPoint.y)
        if gesture == .undecided {
            if downPart == .head {
                // Count horizontal direction changes of at least 10 pt: three quick swings make a rub.
                let dx = p.x - extremeX
                if abs(dx) >= 10 {
                    let dir: CGFloat = dx > 0 ? 1 : -1
                    if swingDirection != 0 && dir != swingDirection { swings += 1 }
                    swingDirection = dir
                    extremeX = p.x
                } else if swingDirection != 0 && (p.x - extremeX) * swingDirection > 0 {
                    extremeX = p.x
                }
                if swings >= 3 && Date().timeIntervalSince(downTime) < 2.5 && abs(p.y - downPoint.y) < 50 {
                    gesture = .rub; holdTimer?.invalidate(); onRub?()
                } else if moved > 45 && swings == 0 {
                    gesture = .drag
                }
            } else if moved > 4 {
                gesture = .drag
            }
            if gesture == .drag {
                holdTimer?.invalidate(); dragged = true; onDragStart?()
                (window as? CompanionWindow)?.beginCarry()
            }
        }
        if gesture == .drag { window.setFrameOrigin(NSPoint(x: p.x - dragOffset.x, y: p.y - dragOffset.y)) }
    }

    // MARK: Test hook: replay gestures (COMPANION_GESTURE_SCRIPT)

    /// A view point on the given body part, nearest the middle of that part.
    func samplePoint(for part: BodyPart) -> NSPoint? {
        var hits: [NSPoint] = []
        for y in stride(from: 4.0, to: bounds.height, by: 6) {
            for x in stride(from: 4.0, to: bounds.width, by: 6) {
                let p = NSPoint(x: x, y: y)
                if let t = renderer.touchTarget(viewPoint: p, viewSize: bounds.size),
                   BodyPart.classify(name: t.name, point: t.point, figure: director.figureRect) == part { hits.append(p) }
            }
        }
        guard !hits.isEmpty else { return nil }
        let cx = hits.map(\.x).reduce(0, +) / CGFloat(hits.count), cy = hits.map(\.y).reduce(0, +) / CGFloat(hits.count)
        return hits.min { hypot($0.x - cx, $0.y - cy) < hypot($1.x - cx, $1.y - cy) }
    }

    /// Feeds synthetic mouse events through the real handlers: "tap", "pet" (hold) or "rub" (swipes).
    func replay(_ kind: String, on part: BodyPart) {
        guard let window, let p = samplePoint(for: part) else { return }
        let inWindow = convert(p, to: nil)
        func ev(_ type: NSEvent.EventType, _ dx: CGFloat = 0) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: inWindow.x + dx, y: inWindow.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        if kind == "drag" || kind == "throw" {
            // Grab, carry up and sideways (screen coordinates), then let go.
            let start = window.convertPoint(toScreen: inWindow)
            func at(_ screen: NSPoint, _ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: window.convertPoint(fromScreen: screen), modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            mouseDown(with: at(start, .leftMouseDown))
            let steps = 36, dist = kind == "throw" ? CGFloat(520) : CGFloat(220)
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let p = NSPoint(x: start.x - dist * t, y: start.y + 330 * sin(t * .pi / 2))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(i)) { self.mouseDragged(with: at(p, .leftMouseDragged)) }
            }
            let end = NSPoint(x: start.x - dist, y: start.y + 330)
            DispatchQueue.main.asyncAfter(deadline: .now() + (kind == "throw" ? 0.016 * Double(steps + 1) : 1.6)) { self.mouseUp(with: at(end, .leftMouseUp)) }
            return
        }
        mouseDown(with: ev(.leftMouseDown))
        switch kind {
        case "pet":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { self.mouseUp(with: ev(.leftMouseUp)) }
        case "rub":
            let xs: [CGFloat] = [8, 16, 24, 16, 4, -8, -16, -6, 6, 18, 26, 14, 2, -10, -18]
            for (i, dx) in xs.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06 * Double(i + 1)) { self.mouseDragged(with: ev(.leftMouseDragged, dx)) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06 * Double(xs.count + 2)) { self.mouseUp(with: ev(.leftMouseUp, -18)) }
        default:
            mouseUp(with: ev(.leftMouseUp))
        }
    }

    override func mouseUp(with event: NSEvent) {
        holdTimer?.invalidate()
        switch gesture {
        case .drag: (window as? CompanionWindow)?.endCarry()
        case .undecided: onTouch?(downPart)
        case .pet, .rub: break
        }
        gesture = .undecided
    }
}
