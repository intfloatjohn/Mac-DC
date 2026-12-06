import AppKit

/// Background life of the companion: schedule (sleep/rest), daylight tint, wandering,
/// the proactive agent loop and reactions to the user's active window. Driven by a 1 s heartbeat.
@MainActor
final class Routines {
    private let window: CompanionWindow
    private let agent: AgentController
    let perch: Perch
    private var timer: Timer?

    private(set) var life: Life = .awake            // what is currently applied
    private var scheduledPrevious: Life?
    private var manual: Life?                       // manual override, held until the schedule changes
    private var first = true

    private var lastLoop = Date()
    private var lastWander = Date()
    private var lastReaction = Date.distantPast
    private var lastApp: String?
    private var appSince = Date()
    private var reacted = false
    private var heartbeat = 0
    var characterName = "Lilith"
    private var lastInteraction = Date()
    private var interactionWoke = false
    private var resleepAfter: TimeInterval = 180

    /// Any touch or chat message: keeps an interaction-woken companion awake a little longer.
    func noteInteraction() { lastInteraction = Date() }

    /// Woken by clicks during sleep hours: awake for now, back to sleep a few minutes after the last interaction.
    func interactionWake() {
        interactionWoke = true
        resleepAfter = TimeInterval.random(in: 150...300)
        noteInteraction()
        setManual(.awake)
    }

    init(window: CompanionWindow, agent: AgentController) {
        self.window = window
        self.agent = agent
        self.perch = Perch(window: window)
        window.onDragStart = { [weak self] in self?.perch.cancel(pauseFor: 120) }
    }

    func start() {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    // MARK: Manual controls

    /// Re-applies the current life state instantly (after the character was swapped).
    func reapplyLife() { first = true; tick() }

    /// `minutes`: hold the state that long, then follow the schedule again (nil = until the schedule changes).
    /// `quiet`: no automatic "good night" line or wake-up greeting (the agent chose this and speaks for itself).
    func setManual(_ l: Life, for minutes: Double? = nil, quiet: Bool = false) {
        manual = l
        manualUntil = minutes.map { Date().addingTimeInterval($0 * 60) }
        quietChange = quiet
        tick()
        quietChange = false
    }
    private var manualUntil: Date?
    private var quietChange = false

    /// When a manual state set for a while ends (nil if none).
    var manualEnds: Date? { manual == nil ? nil : manualUntil }

    func checkInNow() {
        lastLoop = Date()
        Task { await agent.send(checkInPrompt(), silentOnError: false, dropIfNoop: true) }
    }

    // MARK: Heartbeat

    /// May the agent speak up on its own (check-ins, reactions)? Sitting on a window is fine.
    private var canAct: Bool {
        life == .awake && !agent.isBusy && !window.isAsking && !window.director.isWalking
    }

    /// May she walk somewhere on her own (wandering)? Not while she is on a window.
    private var canMove: Bool { canAct && !perch.isActive && !posturePreview }
    /// True while the Settings posture preview has her sitting in place.
    var posturePreview = false
    /// Sent away (off screen): no perching, wandering, window reactions or check-ins until she is called back.
    var away = false

    private func tick() {
        heartbeat += 1
        let s = Settings.shared
        let now = Date()

        // 1. life state
        let scheduled = Schedule.scheduledLife(s, at: now)
        if scheduled != scheduledPrevious { scheduledPrevious = scheduled; manual = nil; manualUntil = nil; interactionWoke = false }
        if let until = manualUntil, now >= until { manual = nil; manualUntil = nil; interactionWoke = false }
        if interactionWoke, manual == .awake, scheduled == .sleeping, now.timeIntervalSince(lastInteraction) > resleepAfter,
           !agent.isBusy, !window.isAsking, !window.isChatting {
            interactionWoke = false
            manual = nil                                   // back to the schedule: she says good night and sleeps
        }
        let target = manual ?? scheduled
        if first || target != life { applyLife(target, instant: first); first = false }

        // 2. daylight tint
        if s.daylightEnabled {
            let c = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
            let minutes = Double(c.hour ?? 0) * 60 + Double(c.minute ?? 0) + Double(c.second ?? 0) / 60
            window.director.tint = Daylight.tint(minutes: minutes, sunrise: s.sunrise, sunset: s.sunset, strength: s.daylightStrength)
        } else {
            window.director.tint = (1, 1, 1)
        }

        if away { return }

        // 2b. sitting on windows
        perch.tick(enabled: s.perch && !posturePreview, allowed: life == .awake)

        // 3. window awareness (polled every 2 s)
        if heartbeat % 2 == 0 { pollWindow(now) }

        guard canAct else { return }

        // 4. wandering
        if s.wander, canMove, now.timeIntervalSince(lastWander) >= s.wanderMinutes * 60 {
            lastWander = now
            window.walk(toFraction: CGFloat.random(in: 0...1))
        }

        // 5. proactive agent loop
        if s.loopMinutes > 0, now.timeIntervalSince(lastLoop) >= s.loopMinutes * 60 {
            checkInNow()
        }
    }

    private func applyLife(_ new: Life, instant: Bool) {
        let old = life
        life = new
        if instant { window.director.setLife(new, instant: true); window.clampToScreen(animated: false); return }
        if away { window.director.setLife(new, instant: true); return }   // off screen: no good-night line, no greeting
        if perch.isActive {                      // come down from the window first; the next tick retries
            perch.release(fall: true)
            life = old
            return
        }
        if new == .sleeping && quietChange {
            window.director.setLife(.sleeping)
            window.clampToScreen(animated: true)
        } else if new == .sleeping {
            window.say("Getting sleepy… good night.", mood: .sleepy)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
                guard let self, self.life == .sleeping else { return }
                self.window.director.setLife(.sleeping)
                self.window.clampToScreen(animated: true)
            }
        } else {
            window.director.setLife(new)
            window.clampToScreen(animated: true)
            if old == .sleeping && new == .awake && !quietChange {
                lastLoop = Date()
                Task { await agent.send("[You just woke up. Greet the user briefly if it feels natural, taking the time of day into account; otherwise reply with exactly NOOP.]",
                                        silentOnError: true, dropIfNoop: true) }
            }
        }
    }

    // MARK: Active window

    /// The frontmost app, or nil if detection is off, nothing is in front, or the app is on the ignore list.
    func currentWindow() -> ActiveWindow.Info? {
        let s = Settings.shared
        guard s.windowAwareness, let info = ActiveWindow.current(includeTitle: s.includeTitle) else { return nil }
        if s.ignoredAppList.contains(info.app.lowercased()) { return nil }
        return info
    }

    func activeWindowDescription() -> String {
        guard Settings.shared.windowAwareness else { return "The user has not allowed window detection (it is off in Settings)." }
        guard let info = currentWindow() else { return "No app to report (nothing else is in front, or it is on the user's ignore list)." }
        return ActiveWindow.describe(info)
            + (Settings.shared.includeTitle && info.title == nil ? " (window title unavailable — needs Screen Recording or Accessibility permission)" : "")
    }

    private func pollWindow(_ now: Date) {
        let s = Settings.shared
        guard s.windowAwareness else { lastApp = nil; return }
        let info = currentWindow()
        if info?.app != lastApp { lastApp = info?.app; appSince = now; reacted = false }
        guard s.reactToWindow, let info, !reacted, canAct, !window.isBubbleVisible,
              now.timeIntervalSince(appSince) >= 12,
              now.timeIntervalSince(lastReaction) >= s.reactCooldownMinutes * 60 else { return }
        reacted = true
        lastReaction = now
        let prompt = "[Context from the app, not from the user: they just switched to \(ActiveWindow.describe(info)). "
            + "React with ONE short, natural line (a comment, tease or tip) only if something relevant comes to mind; otherwise reply with exactly NOOP.]"
        Task { await agent.send(prompt, silentOnError: true, dropIfNoop: true) }
    }

    // MARK: Prompts & context for the agent

    private func checkInPrompt() -> String {
        var p = "[Periodic check-in at \(AgentController.timeDescription()). "
        if Settings.shared.windowAwareness, let info = currentWindow() { p += "The user is in: \(ActiveWindow.describe(info)). " }
        p += "If there is something natural, helpful or charming to say or do right now, do it with your tools (briefly). Otherwise reply with exactly NOOP.]"
        return p
    }

    var agentContext: String {
        let s = Settings.shared
        var lines: [String] = ["Your name is \(characterName); you appear on screen as that character."]
        switch life {
        case .awake: lines.append("Your state: awake.")
        case .resting: lines.append("Your state: resting (quiet; you can still chat).")
        case .sleeping: lines.append("Your state: sleeping (the user just woke you).")
        }
        if let ends = manualEnds { lines.append("You chose this state until \(Schedule.format(Schedule.minutesNow(ends))); then your schedule applies again.") }
        lines.append("Change your state with `set_state` (awake / resting / sleeping) when the user asks or it fits; `leave` walks you off the screen.")
        var sched: [String] = []
        if s.sleepEnabled { sched.append("sleep \(Schedule.format(s.sleepStart))–\(Schedule.format(s.sleepEnd))") }
        if s.restEnabled { sched.append("rest \(Schedule.format(s.restStart))–\(Schedule.format(s.restEnd))") }
        if !sched.isEmpty { lines.append("Your daily schedule: " + sched.joined(separator: ", ") + ".") }
        if s.daylightEnabled {
            let phase = Daylight.phaseName(minutes: Schedule.minutesNow(), sunrise: s.sunrise, sunset: s.sunset)
            lines.append("Outside it is \(phase) (sunrise \(Schedule.format(s.sunrise)), sunset \(Schedule.format(s.sunset))).")
        }
        if s.windowAwareness {
            lines.append("The user's active window: " + (currentWindow().map { ActiveWindow.describe($0) } ?? "unknown") + ".")
        }
        return lines.joined(separator: "\n")
    }
}
