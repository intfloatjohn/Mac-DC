import AppKit

enum Anchor: String, CaseIterable {
    case bottom_right, bottom_left, top_right, top_left, center
}

final class CompanionWindow: NSWindow {
    private(set) var characterView: CharacterView
    let bubbleWindow = BubbleWindow()
    private var bubble: BubbleView { bubbleWindow.bubble }
    private let seatGuide = SeatGuideView(frame: .zero)
    private var guideTimer: Timer?
    private var monitors: [Any] = []

    var director: CompanionRig { characterView.director }
    var onTouch: ((BodyPart) -> Void)?
    var onPet: (() -> Void)?
    var onRub: (() -> Void)?
    static let baseSize = NSSize(width: 420, height: 640)
    /// Transparent margins around the character's area, as fractions of it: hair and dress can swing out (being
    /// carried, thrown, wind) without being clipped by the window edge. Clicks there still pass through.
    static let sideMargin: CGFloat = 0.4, topMargin: CGFloat = 0.22

    /// The character's own area (what the camera fits her into).
    static func contentSize(forScale k: CGFloat) -> NSSize { NSSize(width: baseSize.width * k, height: baseSize.height * k) }

    /// The whole window: content plus margins (never narrower than the speech bubble needs).
    static func size(forScale k: CGFloat) -> NSSize {
        let c = contentSize(forScale: k)
        return NSSize(width: max(c.width * (1 + 2 * sideMargin), 340), height: c.height * (1 + topMargin))
    }

    private var contentSize: NSSize { Self.contentSize(forScale: CGFloat(Settings.shared.scale)) }
    /// Transparent margin on each side / on top, in points.
    private var padSide: CGFloat { max(0, (frame.width - contentSize.width) / 2) }
    private var padTop: CGFloat { max(0, frame.height - contentSize.height) }
    private var settingsObserver: NSObjectProtocol?
    private var moveObserver: NSObjectProtocol?

    /// Only becomes key while the bubble shows an input box, so normal use never steals focus.
    private var inputActive = false
    override var canBecomeKey: Bool { inputActive }
    override var canBecomeMain: Bool { false }
    /// Perched positions may put the transparent top of the window above the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    var onDragStart: (() -> Void)?

    init(kit: CharacterKit) {
        let size = Self.size(forScale: CGFloat(Settings.shared.scale))
        let view = CharacterView(kit: kit, size: size, fitSize: Self.contentSize(forScale: CGFloat(Settings.shared.scale)))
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
        contentView = container
        addChildWindow(bubbleWindow, ordered: .above)
        bubble.onLayout = { [weak self] size in self?.placeBubble(size: size) }
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isBubbleVisible || self.isAsking || self.isChatting { self.placeBubble() } }
        }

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
        let view = CharacterView(kit: kit, size: old.bounds.size, fitSize: contentSize)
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
        characterView.renderer.framing.fitSize = contentSize
        setFrame(f, display: true)
        // While perched the perch keeps her seat on the window edge; clamping here would pull her off it.
        if !director.perched { clampToScreen(animated: false) }
        updateSeatGuide()
    }

    // MARK: Body motion: air physics, being carried, falling

    private var lastMotionOrigin: NSPoint?
    private var velocity = CGVector.zero          // window velocity, points/s (smoothed)
    private var fallVelocity: CGVector?
    private var fallStartY: CGFloat = 0
    private var fallCompletion: ((CGFloat) -> Void)?
    private(set) var isCarried = false

    var isFalling: Bool { fallVelocity != nil }

    /// Called every frame by the character view.
    func motionTick(_ dt: Float) {
        let dt = CGFloat(max(1.0 / 240, min(dt, 0.05)))
        let air = CGFloat(Settings.shared.airThickness)
        if var v = fallVelocity { stepFall(&v, dt: dt, air: air) }
        let o = frame.origin
        defer { lastMotionOrigin = o }
        guard let last = lastMotionOrigin else { return }
        var d = CGVector(dx: o.x - last.x, dy: o.y - last.y)
        // Fades/teleports and screen jumps are not motion through air.
        if alphaValue < 0.5 || hypot(d.dx, d.dy) > 400 { d = .zero; velocity = .zero }
        // Smooth over ~1/10 s: mouse drags arrive unevenly and raw per-frame jumps would jolt the physics.
        let k = 1 - exp(-dt * 10)
        velocity = CGVector(dx: velocity.dx + (d.dx / dt - velocity.dx) * k, dy: velocity.dy + (d.dy / dt - velocity.dy) * k)
        let s = CGFloat(characterView.renderer.camera.scale)
        guard s > 0 else { return }
        director.worldMotion(dx: velocity.dx * dt / s, dy: velocity.dy * dt / s, vx: velocity.dx / s, vy: velocity.dy / s, air: air)
    }

    /// Picked up by the mouse.
    func beginCarry() {
        cancelFall()
        isCarried = true
        director.startDragged()
    }

    /// Let go: falls if she is above the floor (keeping the throw), otherwise is just put down.
    func endCarry() {
        isCarried = false
        let floor = visibleFrame.minY
        if frame.origin.y > floor + 4 {
            let throwV = CGVector(dx: max(-2500, min(2500, velocity.dx)), dy: max(-2500, min(2500, velocity.dy)))
            fall(initialVelocity: throwV) { [weak self] height in
                guard let self else { return }
                if height > 60 { self.director.landed() } else { self.director.stopDragged() }
            }
        } else {
            director.stopDragged()
            clampToScreen(animated: true)
        }
    }

    /// Falls under gravity with air drag (air thickness: thin air falls fast, thick air floats down) until she
    /// reaches the floor; `completion` gets the height fallen (points).
    func fall(initialVelocity: CGVector = .zero, completion: @escaping (CGFloat) -> Void) {
        fallVelocity = initialVelocity
        fallStartY = frame.origin.y
        fallCompletion = completion
    }

    func cancelFall() {
        fallVelocity = nil
        fallCompletion = nil
    }

    private func stepFall(_ v: inout CGVector, dt: CGFloat, air: CGFloat) {
        let gravity: CGFloat = 2600                    // points/s²
        let drag = 0.3 + 3.4 * air                      // per second; terminal speed = gravity / drag
        v.dy -= gravity * dt
        v.dx -= v.dx * drag * dt
        v.dy -= v.dy * drag * dt
        let vis = visibleFrame
        var o = NSPoint(x: frame.origin.x + v.dx * dt, y: frame.origin.y + v.dy * dt)
        let minX = vis.minX - 60 - padSide, maxX = vis.maxX - frame.width + 60 + padSide
        if o.x < minX { o.x = minX; v.dx = 0 } else if o.x > maxX { o.x = maxX; v.dx = 0 }
        if o.y + frame.height > vis.maxY + frame.height * 0.3 && v.dy > 0 { v.dy = 0 }   // don't fly off the top
        if o.y <= vis.minY {
            o.y = vis.minY
            setFrameOrigin(o)
            let fallen = fallStartY - vis.minY
            let done = fallCompletion
            fallVelocity = nil
            fallCompletion = nil
            done?(max(0, fallen))
            return
        }
        setFrameOrigin(o)
        fallVelocity = v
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
        let minX = v.minX - 40 - padSide, maxX = v.maxX - frame.width + 40 + padSide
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

    // MARK: Bubble placement

    /// Puts the bubble above her head (tail pointing down at it); if that would leave the screen, beside her head on
    /// the side with more room (tail pointing at her); always fully on screen.
    func placeBubble(size: NSSize? = nil) {
        let size = size ?? bubble.frame.size
        guard size.width > 0, let vis = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let r = characterView.renderer
        let target = r.framing.target.width > 0 ? r.framing.target : r.bounds
        let s = CGFloat(r.camera.scale)
        let head = characterView.screenPoint(model: CGPoint(x: CGFloat(r.camera.centerX), y: target.maxY))
        let halfBody = min(target.width * 0.3 * s, 140)           // half her body width on screen (hair aside)
        var origin = NSPoint(x: head.x - size.width / 2, y: head.y + 2)
        var edge = BubbleView.TailEdge.bottom
        if origin.y + size.height > vis.maxY {
            let rightX = head.x + halfBody + 6, leftX = head.x - halfBody - 6 - size.width
            let roomRight = vis.maxX - rightX - size.width, roomLeft = leftX - vis.minX
            let y = min(max(head.y - size.height * 0.75, vis.minY), vis.maxY - size.height)
            if roomRight >= 0 || roomLeft >= 0 {
                let useRight = roomRight >= 0 && (roomLeft < 0 || head.x < vis.midX)
                origin = NSPoint(x: useRight ? rightX : leftX, y: y)
                edge = useRight ? .left : .right
            } else {
                origin.y = vis.maxY - size.height          // no room anywhere: stay on screen
            }
        }
        origin.x = min(max(origin.x, vis.minX + 4), vis.maxX - size.width - 4)
        bubble.tailEdge = edge
        bubble.tailPosition = edge == .bottom ? head.x - origin.x : min(max(head.y - 30 - origin.y, 20), size.height - 20)
        bubbleWindow.setFrame(NSRect(origin: origin, size: size), display: true)
        bubble.setFrameOrigin(.zero)
    }

    var isBubbleVisible: Bool { !bubble.isHidden && bubble.alphaValue > 0.1 }

    // MARK: Speech

    func say(_ text: String, mood: Mood) {
        director.setMood(mood)
        director.speak(characters: text.count)
        bubble.show(text, in: bubbleWindow.contentView!)
    }

    /// Shows a question with an input box; the window takes keyboard focus until answered.
    func ask(_ question: String, choices: [String], placeholder: String?, mood: Mood, completion: @escaping (String?) -> Void) {
        director.setMood(mood)
        director.speak(characters: question.count)
        bubbleWindow.setInteractive(true)
        NSApp.activate(ignoringOtherApps: true)
        bubble.ask(question, choices: choices, placeholder: placeholder, in: bubbleWindow.contentView!, completion: completion)
        bubbleWindow.makeKeyAndOrderFront(nil)
        bubbleWindow.makeFirstResponder(bubble.inputField)
    }

    func endAsk() {
        bubble.endAsk()
        inputActive = false
        // Hand keyboard focus back to the app the user was in (unless they're typing in our chat/settings).
        bubbleWindow.setInteractive(false)
        if NSApp.keyWindow === bubbleWindow || NSApp.keyWindow === self { NSApp.deactivate() }
        orderFrontRegardless()
    }

    var isAsking: Bool { bubble.isAsking }
    var isChatting: Bool { bubble.isChatting }

    /// Opens the daily-chat bubble (input box inside the speech bubble); the window takes focus while it is open.
    func openChat(_ prompt: String, mood: Mood = .happy, onSend: @escaping (String) -> Void) {
        director.setMood(mood)
        director.speak(characters: prompt.count)
        bubbleWindow.setInteractive(true)
        bubble.onChatSend = onSend
        bubble.onChatClosed = { [weak self] in
            guard let self, !self.bubble.isAsking else { return }
            self.bubbleWindow.setInteractive(false)
            if NSApp.keyWindow === self.bubbleWindow { NSApp.deactivate() }
        }
        NSApp.activate(ignoringOtherApps: true)
        bubble.openChat(prompt, in: bubbleWindow.contentView!)
        bubbleWindow.makeKeyAndOrderFront(nil)
        bubbleWindow.makeFirstResponder(bubble.inputField)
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
        if isAway || isTravelling { if !ignoresMouseEvents { ignoresMouseEvents = true }; return }
        let p = convertPoint(fromScreen: NSEvent.mouseLocation)
        let onBubble = false   // the bubble has its own window and takes its own clicks
        let hit = onBubble || characterView.isOnCharacter(p)
        if ignoresMouseEvents == hit { ignoresMouseEvents = !hit }
    }

    // MARK: Away (sent off / called back)

    /// Off screen: the window is hidden and rendering is paused.
    private(set) var isAway = false
    /// Walking (or fading) off or back on.
    private(set) var isTravelling = false
    private var homeOrigin: NSPoint?
    private var leftToLeft = false

    /// Walks off the nearer side of the screen (or fades out if she can't walk now), then hides.
    /// `home` is where she comes back to (defaults to where she is now).
    func leave(walk: Bool, home: NSPoint? = nil, completion: (() -> Void)? = nil) {
        guard !isAway, !isTravelling else { return }
        isTravelling = true
        ignoresMouseEvents = true
        bubble.hide()
        homeOrigin = home ?? frame.origin
        let v = visibleFrame
        let toLeft = frame.midX - v.minX < v.maxX - frame.midX
        leftToLeft = toLeft
        let finish = { [weak self] in
            guard let self else { return }
            self.orderOut(nil)
            self.characterView.isPaused = true
            if walk { self.director.endTravelWalk(toLeft: toLeft) }
            self.isAway = true
            self.isTravelling = false
            completion?()
        }
        guard walk, director.canTravelWalk else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.6
                animator().alphaValue = 0
            }, completionHandler: finish)
            return
        }
        let target = NSPoint(x: toLeft ? v.minX - frame.width : v.maxX, y: frame.origin.y)
        let duration = travelDuration(abs(target.x - frame.origin.x))
        director.startTravelWalk(toLeft: toLeft)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .linear)
            animator().setFrame(NSRect(origin: target, size: frame.size), display: true)
        }, completionHandler: finish)
        // Fade during the last stretch, so she doesn't pop up on a neighbouring display.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration * 0.75) { [weak self] in
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration * 0.25
                self?.animator().alphaValue = 0
            }
        }
    }

    /// Comes back to where she left (kept on screen): walks in from the side she left by, or fades in.
    func arrive(walk: Bool, completion: (() -> Void)? = nil) {
        guard isAway, !isTravelling else { completion?(); return }
        isTravelling = true
        characterView.isPaused = false
        setFrameOrigin(homeOrigin ?? frame.origin)
        let home = clamped(homeOrigin ?? frame.origin)
        let v = visibleFrame
        let finish = { [weak self] in
            guard let self else { return }
            self.isAway = false
            self.isTravelling = false
            self.updateClickThrough()
            completion?()
        }
        guard walk, director.canTravelWalk else {
            setFrameOrigin(home)
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.6
                animator().alphaValue = 1
            }, completionHandler: finish)
            return
        }
        let fromLeft = leftToLeft
        setFrameOrigin(NSPoint(x: fromLeft ? v.minX - frame.width : v.maxX, y: home.y))
        alphaValue = 1
        orderFrontRegardless()
        let duration = travelDuration(abs(home.x - frame.origin.x))
        director.startTravelWalk(toLeft: !fromLeft)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: .linear)
            animator().setFrame(NSRect(origin: home, size: frame.size), display: true)
        }, completionHandler: { [weak self] in
            self?.director.endTravelWalk(toLeft: !fromLeft)
            finish()
        })
    }

    /// Walking pace, sped up for long distances so it never takes more than about 4 s.
    private func travelDuration(_ distance: CGFloat) -> TimeInterval {
        Double(distance / max(260, distance / 4))
    }

    // MARK: Positioning

    private var visibleFrame: NSRect { (screen ?? NSScreen.main)?.visibleFrame ?? .zero }

    func clamped(_ origin: NSPoint) -> NSPoint {
        let v = visibleFrame
        // Allow the transparent margins to hang off-screen so the character itself can reach the edges.
        let m: CGFloat = director.life == .awake ? 60 : 0   // wide bed/sofa poses must stay fully on screen
        let x = min(max(origin.x, v.minX - m - padSide), v.maxX - frame.width + m + padSide)
        let y = min(max(origin.y, v.minY - 8), v.maxY - frame.height + padTop)
        return NSPoint(x: x, y: y)
    }

    func clampToScreen(animated: Bool) { setOrigin(clamped(frame.origin), animated: animated, walk: false) }

    func move(to anchor: Anchor, animated: Bool = true) {
        let v = visibleFrame
        let origin: NSPoint
        switch anchor {
        case .bottom_right: origin = NSPoint(x: v.maxX - frame.width + 40 + padSide, y: v.minY)
        case .bottom_left:  origin = NSPoint(x: v.minX - 40 - padSide, y: v.minY)
        case .top_right:    origin = NSPoint(x: v.maxX - frame.width + 40 + padSide, y: v.maxY - frame.height + padTop)
        case .top_left:     origin = NSPoint(x: v.minX - 40 - padSide, y: v.maxY - frame.height + padTop)
        case .center:       origin = NSPoint(x: v.midX - frame.width / 2, y: v.midY - contentSize.height / 2)
        }
        setOrigin(clamped(origin), animated: animated, walk: animated)
    }

    /// Explicit coordinates are measured from the top-left of the visible area.
    func move(toX x: CGFloat, y: CGFloat, animated: Bool = true) {
        let v = visibleFrame
        setOrigin(clamped(NSPoint(x: v.minX + x - padSide, y: v.maxY - y - frame.height + padTop)), animated: animated, walk: animated)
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
