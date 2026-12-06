import AppKit

enum Anchor: String, CaseIterable {
    case bottom_right, bottom_left, top_right, top_left, center
}

final class CompanionWindow: NSWindow {
    private(set) var characterView: CharacterView
    private let bubble = BubbleView(frame: .zero)
    private let seatGuide = SeatGuideView(frame: .zero)
    private var guideTimer: Timer?
    private var monitors: [Any] = []

    var director: CompanionRig { characterView.director }
    var onTouch: ((BodyPart) -> Void)?
    var onPet: (() -> Void)?
    var onRub: (() -> Void)?
    static let baseSize = NSSize(width: 420, height: 640)
    /// Height scales with the setting; width never drops below what the speech bubble needs.
    static func size(forScale k: CGFloat) -> NSSize {
        NSSize(width: max(baseSize.width * k, 340), height: baseSize.height * k)
    }
    private var settingsObserver: NSObjectProtocol?

    /// Only becomes key while the bubble shows an input box, so normal use never steals focus.
    private var inputActive = false
    override var canBecomeKey: Bool { inputActive }
    override var canBecomeMain: Bool { false }
    /// Perched positions may put the transparent top of the window above the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    var onDragStart: (() -> Void)?

    init(kit: CharacterKit) {
        let size = Self.size(forScale: CGFloat(Settings.shared.scale))
        let view = CharacterView(kit: kit, size: size)
        characterView = view
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = Settings.shared.alwaysOnTop ? .floating : .normal
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        seatGuide.frame = container.bounds
        seatGuide.autoresizingMask = [.width, .height]
        seatGuide.isHidden = true
        container.addSubview(seatGuide)
        container.addSubview(bubble)
        contentView = container

        wire(view)
        installClickThrough()
        settingsObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String ?? "*"
            MainActor.assumeIsolated {
                if key == "scale" || key == "*" { self?.applyScale() }
                if key == "alwaysOnTop" || key == "*" { self?.level = Settings.shared.alwaysOnTop ? .floating : .normal }
            }
        }
        move(to: .bottom_right, animated: false)
    }

    private func wire(_ view: CharacterView) {
        view.onTouch = { [weak self] part in
            guard let self else { return }
            if let handler = self.onTouch { handler(part) } else { self.director.react(to: part, intensity: 1) }
        }
        view.onPet = { [weak self] in self?.onPet?() }
        view.onRub = { [weak self] in self?.onRub?() }
        view.onDragStart = { [weak self] in self?.onDragStart?() }
    }

    /// Swaps in another character, keeping the window where it is (bottom-centre anchored).
    func setCharacter(_ kit: CharacterKit) {
        let old = characterView
        old.isPaused = true
        let view = CharacterView(kit: kit, size: old.bounds.size)
        view.autoresizingMask = [.width, .height]
        contentView?.addSubview(view, positioned: .below, relativeTo: seatGuide)
        old.removeFromSuperview()
        characterView = view
        wire(view)
    }

    deinit {
        monitors.forEach { NSEvent.removeMonitor($0) }
        if let o = settingsObserver { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: Scale

    /// Resizes the window around its bottom-center so the character keeps standing in the same place.
    func applyScale() {
        let size = Self.size(forScale: CGFloat(Settings.shared.scale))
        guard abs(size.width - frame.width) > 0.5 || abs(size.height - frame.height) > 0.5 else { return }
        var f = frame
        f.origin.x = f.midX - size.width / 2
        f.size = size
        if !bubble.isAsking { bubble.hide() }
        setFrame(f, display: true)
        // While perched the perch keeps her seat on the window edge; clamping here would pull her off it.
        if !director.perched { clampToScreen(animated: false) }
        updateSeatGuide()
    }

    // MARK: Posture preview guide

    /// Shows a dashed line where a window's top edge meets her when sitting.
    func showSeatGuide(_ on: Bool) {
        seatGuide.isHidden = !on
        guideTimer?.invalidate()
        guard on else { return }
        updateSeatGuide()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateSeatGuide() } }
        RunLoop.main.add(t, forMode: .common)
        guideTimer = t
    }

    func updateSeatGuide() {
        guard !seatGuide.isHidden else { return }
        seatGuide.lineY = characterView.renderer.framing.viewPoint(model: director.seatPoint, viewSize: characterView.bounds.size).y
    }

    /// Walks along the current row to a horizontal position (0 = left edge, 1 = right edge).
    func walk(toFraction f: CGFloat) {
        let v = visibleFrame
        let minX = v.minX - 40, maxX = v.maxX - frame.width + 40
        setOrigin(clamped(NSPoint(x: minX + (maxX - minX) * f, y: frame.origin.y)), animated: true, walk: true)
    }

    // MARK: Perching support

    /// Window origin that puts her seat at `edge` (Cocoa screen coordinates of a window's top edge).
    func perchOrigin(edge: NSPoint) -> NSPoint {
        let seat = characterView.renderer.framing.viewPoint(model: director.seatPoint, viewSize: characterView.bounds.size)
        return NSPoint(x: edge.x - seat.x, y: edge.y - seat.y)
    }

    /// Vertical room (points) needed above a window's top edge to fit her sitting, head included.
    var perchHeadroom: CGFloat { (director.sitTop - director.seatPoint.y) * CGFloat(characterView.renderer.camera.scale) + 24 }

    /// Walks horizontally (along the current row) so that the window origin ends at x.
    func walk(toOriginX x: CGFloat, completion: @escaping () -> Void) {
        setOrigin(NSPoint(x: x, y: frame.origin.y), animated: true, walk: true, completion: completion)
    }

    /// Fades out, moves, fades back in. `midpoint` runs while she is invisible (e.g. to change pose).
    func teleport(to origin: NSPoint, midpoint: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.setFrame(NSRect(origin: origin, size: self.frame.size), display: true)
            midpoint?()
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                self.animator().alphaValue = 1
            }, completionHandler: { completion?() })
        })
    }

    /// Plain eased move without the walk cycle (hopping up, falling down).
    func glide(to origin: NSPoint, duration: TimeInterval, timing: CAMediaTimingFunctionName, completion: @escaping () -> Void) {
        let target = NSRect(origin: origin, size: frame.size)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: timing)
            animator().setFrame(target, display: true)
        }, completionHandler: completion)
    }

    /// Cocoa origin that puts the window on the floor (bottom of the visible area) at its current x.
    var floorOrigin: NSPoint { NSPoint(x: frame.origin.x, y: visibleFrame.minY) }

    func screenVisibleFrame(containing rect: NSRect) -> NSRect {
        (NSScreen.screens.first { $0.frame.intersects(rect) } ?? screen ?? NSScreen.main)?.visibleFrame ?? .zero
    }

    var isBubbleVisible: Bool { !bubble.isHidden && bubble.alphaValue > 0.1 }

    // MARK: Speech

    func say(_ text: String, mood: Mood) {
        director.setMood(mood)
        director.speak(characters: text.count)
        bubble.show(text, in: contentView!)
    }

    /// Shows a question with an input box; the window takes keyboard focus until answered.
    func ask(_ question: String, choices: [String], placeholder: String?, mood: Mood, completion: @escaping (String?) -> Void) {
        director.setMood(mood)
        director.speak(characters: question.count)
        inputActive = true
        ignoresMouseEvents = false
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        bubble.ask(question, choices: choices, placeholder: placeholder, in: contentView!, completion: completion)
    }

    func endAsk() {
        bubble.endAsk()
        inputActive = false
        // Hand keyboard focus back to the app the user was in (unless they're typing in our chat/settings).
        if NSApp.keyWindow === self { NSApp.deactivate() }
        orderFrontRegardless()
    }

    var isAsking: Bool { bubble.isAsking }
    var isChatting: Bool { bubble.isChatting }

    /// Opens the daily-chat bubble (input box inside the speech bubble); the window takes focus while it is open.
    func openChat(_ prompt: String, mood: Mood = .happy, onSend: @escaping (String) -> Void) {
        director.setMood(mood)
        director.speak(characters: prompt.count)
        inputActive = true
        ignoresMouseEvents = false
        bubble.onChatSend = onSend
        bubble.onChatClosed = { [weak self] in
            guard let self, !self.bubble.isAsking else { return }
            self.inputActive = false
            if NSApp.keyWindow === self { NSApp.deactivate() }
        }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        bubble.openChat(prompt, in: contentView!)
    }

    func endChat() { bubble.endChat() }
    func debugChatSubmit(_ text: String) { bubble.debugSubmit(text) }

    func hideBubble() { bubble.hide() }

    // MARK: Click-through: transparent areas pass clicks to the apps underneath

    private func installClickThrough() {
        let handler: (NSEvent?) -> Void = { [weak self] _ in self?.updateClickThrough() }
        if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp], handler: { handler($0) }) { monitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp], handler: { handler($0); return $0 }) { monitors.append(l) }
    }

    private func updateClickThrough() {
        let p = convertPoint(fromScreen: NSEvent.mouseLocation)
        let onBubble = !bubble.isHidden && bubble.alphaValue > 0.1 && bubble.frame.contains(p)
        let hit = onBubble || characterView.isOnCharacter(p)
        if ignoresMouseEvents == hit { ignoresMouseEvents = !hit }
    }

    // MARK: Positioning

    private var visibleFrame: NSRect { (screen ?? NSScreen.main)?.visibleFrame ?? .zero }

    func clamped(_ origin: NSPoint) -> NSPoint {
        let v = visibleFrame
        // Allow the transparent margins to hang off-screen so the character itself can reach the edges.
        let m: CGFloat = director.life == .awake ? 60 : 0   // wide bed/sofa poses must stay fully on screen
        let x = min(max(origin.x, v.minX - m), v.maxX - frame.width + m)
        let y = min(max(origin.y, v.minY - 8), v.maxY - frame.height)
        return NSPoint(x: x, y: y)
    }

    func clampToScreen(animated: Bool) { setOrigin(clamped(frame.origin), animated: animated, walk: false) }

    func move(to anchor: Anchor, animated: Bool = true) {
        let v = visibleFrame
        let origin: NSPoint
        switch anchor {
        case .bottom_right: origin = NSPoint(x: v.maxX - frame.width + 40, y: v.minY)
        case .bottom_left:  origin = NSPoint(x: v.minX - 40, y: v.minY)
        case .top_right:    origin = NSPoint(x: v.maxX - frame.width + 40, y: v.maxY - frame.height)
        case .top_left:     origin = NSPoint(x: v.minX - 40, y: v.maxY - frame.height)
        case .center:       origin = NSPoint(x: v.midX - frame.width / 2, y: v.midY - frame.height / 2)
        }
        setOrigin(clamped(origin), animated: animated, walk: animated)
    }

    /// Explicit coordinates are measured from the top-left of the visible area.
    func move(toX x: CGFloat, y: CGFloat, animated: Bool = true) {
        let v = visibleFrame
        setOrigin(clamped(NSPoint(x: v.minX + x, y: v.maxY - y - frame.height)), animated: animated, walk: animated)
    }

    private func setOrigin(_ origin: NSPoint, animated: Bool, walk: Bool, completion: (() -> Void)? = nil) {
        let target = NSRect(origin: origin, size: frame.size)
        let dx = origin.x - frame.origin.x
        let distance = hypot(dx, origin.y - frame.origin.y)
        guard animated, distance > 4 else { setFrame(target, display: true); completion?(); return }

        if walk && !director.walksWhenMoving { teleport(to: origin, completion: completion); return }
        let duration = walk ? max(0.8, Double(distance) / 260) : 0.3
        let toLeft = dx < 0
        if walk { director.startWalk(toLeft: toLeft) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: walk ? .linear : .easeInEaseOut)
            animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            if walk { self?.director.endWalk(toLeft: toLeft) }
            completion?()
        })
    }

    func toggleAlwaysOnTop() -> Bool {
        level = (level == .floating) ? .normal : .floating
        return level == .floating
    }
}

/// Dashed red line marking the seat height during posture preview. Never takes clicks.
final class SeatGuideView: NSView {
    var lineY: CGFloat = 0 { didSet { if abs(lineY - oldValue) > 0.25 { needsDisplay = true } } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: 8, y: lineY)); p.line(to: NSPoint(x: bounds.width - 8, y: lineY))
        p.lineWidth = 2
        p.setLineDash([8, 5], count: 2, phase: 0)
        NSColor.systemRed.withAlphaComponent(0.9).setStroke()
        p.stroke()
        let label = NSAttributedString(string: " window edge ", attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium),
                                                                              .foregroundColor: NSColor.white, .backgroundColor: NSColor.systemRed])
        label.draw(at: NSPoint(x: 10, y: lineY + 3))
    }
}
