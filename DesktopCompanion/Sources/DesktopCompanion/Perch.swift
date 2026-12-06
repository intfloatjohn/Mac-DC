import AppKit

/// Lets the companion sit on the top edge of the frontmost window: walks over, hops up, rides along as the
/// window moves, hops to the next window when you switch, and falls if the window goes away.
@MainActor
final class Perch {
    private enum Phase { case idle, walking, hopping, sitting, falling }

    private let window: CompanionWindow
    private var phase = Phase.idle
    private var targetID: Int?
    private var fraction: CGFloat = 0.3          // where along the top edge she sits (0…1)
    private var generation = 0                   // invalidates callbacks from an abandoned approach
    private var pausedUntil = Date.distantPast
    private var cooldownUntil = Date.distantPast
    private var candidateID: Int?
    private var candidateSince = Date()
    private var follow: Timer?

    private let debug = ProcessInfo.processInfo.environment["COMPANION_PERCH_LOG"] != nil
    var isActive: Bool { phase != .idle }
    var isSitting: Bool { phase == .sitting }

    init(window: CompanionWindow) { self.window = window }

    // MARK: Once per second

    /// `allowed` is false while she sleeps/rests or the user is dragging her.
    func tick(enabled: Bool, allowed: Bool) {
        guard enabled, allowed, window.director.canPerch, Date() >= pausedUntil else {
            if isActive { release(fall: phase == .sitting) }
            return
        }
        let top = ActiveWindow.perchCandidate(fits: { eligible($0) })
        if debug {
            let seatY = top.map { window.perchOrigin(edge: edgePoint($0.frame)).y }
            print("perch phase=\(phase) top=\(top.map { "id \($0.id) frame \($0.frame) eligible \(eligible($0.frame))" } ?? "none") win=\(window.frame.origin) wantY=\(seatY.map { String(format: "%.0f", $0) } ?? "-") headroom=\(Int(window.perchHeadroom))")
            fflush(stdout)
        }
        if top?.id != candidateID { candidateID = top?.id; candidateSince = Date() }
        guard let top else { return }

        switch phase {
        case .idle:
            guard Date() >= cooldownUntil, !window.isAsking, Date().timeIntervalSince(candidateSince) >= 3 else { return }
            approach(top)
        case .sitting:
            // The window in front changed and stayed that way: hop over to it.
            if top.id != targetID, Date().timeIntervalSince(candidateSince) >= 6, !window.isAsking {
                transfer(to: top)
            }
        default: break
        }
    }

    // MARK: Controls

    /// Stand up (or fall) and stay off windows for `seconds`.
    func cancel(pauseFor seconds: TimeInterval) {
        pausedUntil = Date().addingTimeInterval(seconds)
        if isActive { release(fall: false) }
    }

    /// Allows perching again right away (ends a pause from cancel()).
    func resume() { pausedUntil = .distantPast; cooldownUntil = .distantPast }

    func release(fall shouldFall: Bool) {
        guard phase != .falling else { return }   // let the fall finish so she lands properly
        generation += 1
        follow?.invalidate()
        if shouldFall && phase == .sitting { fall(); return }
        window.director.standUp()
        if phase == .walking || phase == .hopping { window.director.endWalk(toLeft: false) }
        phase = .idle
        cooldownUntil = Date().addingTimeInterval(8)
    }

    // MARK: Geometry

    private func visible(for frame: CGRect) -> CGRect { window.screenVisibleFrame(containing: frame) }

    /// Needs room above for her head, and must not be (almost) the whole screen height or sit at the very bottom.
    private func eligible(_ f: CGRect) -> Bool {
        let v = visible(for: f)
        return f.maxY + window.perchHeadroom <= v.maxY && f.maxY >= v.minY + 80 && f.width >= 300
    }

    private func edgePoint(_ f: CGRect) -> NSPoint {
        let margin: CGFloat = 60
        let x = f.minX + margin + fraction * max(0, f.width - margin * 2)
        return NSPoint(x: x, y: f.maxY)
    }

    // MARK: Phases

    private func approach(_ target: ActiveWindow.Geometry, delay: TimeInterval = 0) {
        generation += 1
        let gen = generation
        targetID = target.id
        fraction = CGFloat.random(in: 0.15...0.85)
        phase = .walking
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == gen else { return }
            guard let g = ActiveWindow.geometry(id: target.id) else { self.abort(); return }
            let origin = self.window.perchOrigin(edge: self.edgePoint(g.frame))
            if !self.window.director.walksWhenMoving { self.appear(at: origin, gen: gen); return }
            self.window.walk(toOriginX: origin.x) { [weak self] in
                guard let self, self.generation == gen else { return }
                self.hop(gen)
            }
        }
    }

    private func hop(_ gen: Int) {
        guard let id = targetID, let g = ActiveWindow.geometry(id: id), eligible(g.frame) else { abort(); return }
        phase = .hopping
        window.director.sit()
        let origin = window.perchOrigin(edge: edgePoint(g.frame))
        window.glide(to: origin, duration: 0.45, timing: .easeOut) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.phase = .sitting
            self.startFollowing(gen)
        }
    }

    /// Hop straight from the current window to another one (no walking through the air).
    private func transfer(to target: ActiveWindow.Geometry) {
        generation += 1
        let gen = generation
        follow?.invalidate()
        targetID = target.id
        fraction = CGFloat.random(in: 0.15...0.85)
        let origin = window.perchOrigin(edge: edgePoint(target.frame))
        if !window.director.walksWhenMoving { appear(at: origin, gen: gen); return }
        phase = .hopping
        window.director.standUp()
        window.glide(to: origin, duration: 0.6, timing: .easeInEaseOut) { [weak self] in
            guard let self, self.generation == gen else { return }
            guard let g = ActiveWindow.geometry(id: target.id), self.eligible(g.frame) else { self.fall(); return }
            self.window.director.sit()
            self.phase = .sitting
            self.startFollowing(gen)
        }
    }

    /// Fade out where she is and fade in already sitting on the window.
    private func appear(at origin: NSPoint, gen: Int) {
        phase = .hopping
        window.teleport(to: origin, midpoint: { [weak self] in self?.window.director.sit() }) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.phase = .sitting
            self.startFollowing(gen)
        }
    }

    private func abort() {
        generation += 1
        phase = .idle
        window.director.endWalk(toLeft: false)
        cooldownUntil = Date().addingTimeInterval(8)
    }

    private func startFollowing(_ gen: Int) {
        follow?.invalidate()
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == gen, self.phase == .sitting, let id = self.targetID else { return }
                guard let g = ActiveWindow.geometry(id: id), self.eligible(g.frame) else { self.fall(); return }
                let o = self.window.perchOrigin(edge: self.edgePoint(g.frame))
                if abs(o.x - self.window.frame.origin.x) > 0.4 || abs(o.y - self.window.frame.origin.y) > 0.4 {
                    self.window.setFrameOrigin(o)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        follow = t
    }

    /// The window closed, was minimised or moved out of reach.
    private func fall() {
        generation += 1
        let gen = generation
        follow?.invalidate()
        phase = .falling
        window.director.startFalling()
        window.glide(to: window.floorOrigin, duration: 0.55, timing: .easeIn) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.window.director.landed()
            self.phase = .idle
            self.cooldownUntil = Date().addingTimeInterval(15)
        }
    }
}
