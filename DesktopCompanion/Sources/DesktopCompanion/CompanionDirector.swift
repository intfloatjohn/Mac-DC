import Foundation
import CoreGraphics
import CSpine

enum Mood: String, CaseIterable {
    case idle, happy, thinking, speaking, sleepy, sad, surprised, angry, shy
}

/// Decides which Spine animations play: a body pose on track 0, a facial expression on track 1,
/// a talking mouth on track 2 and a constant blink on track 3. Also owns life state (awake / resting on the
/// sofa / sleeping in bed), outfit changes, daylight tint and idle fidgets.
final class CompanionDirector: CompanionRig {
    let character: SpineCharacter
    weak var renderer: CharacterRenderer?
    private(set) var mood = Mood.idle
    private(set) var life = Life.awake

    // Camera frames (skeleton units) measured from the poses.
    var awakeRect = CGRect.zero
    static let sleepRect = CGRect(x: -2040, y: 1880, width: 4830, height: 1150)
    static let sofaRect = CGRect(x: -1615, y: -2, width: 3560, height: 3220)

    static let awakeSkins = ["default", "default/casual", "default/glasses_none", "default/hat_none"]
    static let sofaSkins = ["default", "default/casual", "default/sofa", "default/glasses_none", "default/hat_none"]
    static let sleepSkins = ["default", "default/pajamas", "default/bedding", "default/glasses_none", "default/hat_none"]

    private static let fidgets: [Life: [String]] = [
        .awake: ["stand_casual_look_around", "stand_casual_stretch", "stand_casual_small_yawn",
                 "stand_casual_arrange", "stand_casual_rub_head", "stand_casual_lazy_wave",
                 "stand_casual_squint", "stand_casual_music", "stand_casual_look_down"],
        .resting: ["sit_casual_turnhead", "sit_casual_shake_leg", "sit_casual_sofa_doubt"],
        .sleeping: ["sleep_pajamas_mumble"],
    ]

    private struct Look { var bodies: [String]; var faces: [String] }
    private static let looks: [Mood: Look] = [
        .happy:     Look(bodies: ["stand_casual_clap", "stand_casual_greet", "stand_casual_happy_sigh"],
                         faces: ["emoji_smile_1", "emoji_smile_2", "emoji_smile_3", "emoji_smile_4"]),
        .thinking:  Look(bodies: ["stand_casual_think"], faces: ["emoji_daze_1", "emoji_calm_1"]),
        .sleepy:    Look(bodies: ["stand_casual_yawn", "stand_casual_drowsy"], faces: ["emoji_sleepy_1", "emoji_sleepy_2"]),
        .sad:       Look(bodies: ["stand_casual_look_down", "stand_casual_fake_wronged"], faces: ["emoji_sad_1", "emoji_sad_2", "emoji_wronged_1"]),
        .surprised: Look(bodies: ["stand_casual_tense"], faces: ["emoji_surprise_1", "emoji_surprise_2", "emoji_surprise_3"]),
        .angry:     Look(bodies: ["stand_casual_fake_angry"], faces: ["emoji_angry_1", "emoji_angry_2"]),
        .shy:       Look(bodies: ["stand_casual_blush", "stand_casual_shy_giggle"], faces: ["emoji_awkward_1", "emoji_smile_5"]),
    ]

    private var talkRemaining: Float = 0
    private var expressionAge: Float = 0
    private var idleClock: Float = 0
    private var nextFidget: Float = 25
    private(set) var isWalking = false

    // Look: daylight tint and outfit-change fade.
    var tint: Daylight.RGB = (1, 1, 1)
    private enum Fade { case none, out, in_ }
    private var fadeState = Fade.none
    private var fade: Float = 1
    private var pendingSwap: (skins: [String], then: () -> Void)?
    private var timers: [(left: Float, fire: () -> Void)] = []

    /// True while sitting on top of a window.
    private(set) var perched = false

    private var idleName: String {
        switch life {
        case .awake: return perched ? "sit_casual_idle" : "stand_casual_idle"
        case .resting: return "sit_casual_sofa_idle"
        case .sleeping: return "sleep_pajamas_idle"
        }
    }

    var animationNames: [String] { character.animationNames }
    /// Hips in the sit pose (her hands rest on the edge there) and the top of her head.
    var seatPoint: CGPoint { CGPoint(x: 0, y: 2090 - seatOffset) }
    private var seatOffset: CGFloat = 0
    var canPerch: Bool { true }
    func applyPosture(_ p: Posture) { seatOffset = CGFloat(p.seatOffset); posture = p }
    private var posture = Posture()
    var effectivePosture: Posture { posture }
    var sitTop: CGFloat { 4180 }

    func attach(renderer: CharacterRenderer, host: CharacterHost) {
        self.renderer = renderer
        awakeRect = renderer.bounds
    }

    init(character: SpineCharacter) {
        self.character = character
        character.set(idleName, track: 0, loop: true, mix: 0)
        character.set("emoji_front_blink", track: 3, loop: true, mix: 0)
        rollFidget()
    }

    // MARK: Per-frame

    func tick(_ dt: Float) {
        // delayed actions
        var due: [() -> Void] = []
        timers = timers.compactMap { var t = $0; t.left -= dt; if t.left <= 0 { due.append(t.fire); return nil }; return t }
        due.forEach { $0() }

        // outfit fade
        switch fadeState {
        case .out:
            fade -= dt / 0.3
            if fade <= 0 {
                fade = 0
                if let p = pendingSwap { character.applySkins(p.skins); p.then() }
                pendingSwap = nil
                fadeState = .in_
            }
        case .in_:
            fade += dt / 0.3
            if fade >= 1 { fade = 1; fadeState = .none }
        case .none: break
        }
        character.skeleton.pointee.color = spColor(r: tint.r, g: tint.g, b: tint.b, a: fade)

        if talkRemaining > 0 {
            talkRemaining -= dt
            if talkRemaining <= 0 { character.clear(track: 2, mix: 0.15) }
        }
        // Her expressions, talking mouth and blink are drawn for the front-facing head: during the side-view walks
        // they would float in mid-air, so those tracks stay empty while she walks.
        if isWalking {
            talkRemaining = 0
            for t: Int32 in 1...3 where character.current(track: t) != nil { character.clear(track: t, mix: 0.1) }
        }
        let talking = talkRemaining > 0
        if mood != .idle && mood != .speaking && !talking {
            expressionAge += dt
            if expressionAge > 7 { clearExpression() }
        }
        if mood == .idle && !talking && !isWalking && Settings.shared.fidgets {
            idleClock += dt
            if idleClock >= nextFidget { fidget() }
        }
    }

    private func after(_ seconds: Float, _ f: @escaping () -> Void) { timers.append((seconds, f)) }

    private func swapSkins(_ skins: [String], then: @escaping () -> Void) {
        pendingSwap = (skins, then)
        fadeState = .out
    }

    // MARK: Life state

    /// Moves between awake / resting (sofa) / sleeping (bed), playing the transition animations.
    func setLife(_ new: Life, instant: Bool = false) {
        if instant { applyInstant(new); return }
        guard new != life else { return }
        switch (life, new) {
        case (.awake, .sleeping): goToSleep()
        case (.awake, .resting): goToRest()
        case (.sleeping, .awake): wakeFromSleep()
        case (.resting, .awake): leaveRest()
        default: // sleeping <-> resting: stand up first
            let wait: Float = life == .sleeping ? 6.5 : 4.0
            setLife(.awake)
            after(wait) { [weak self] in self?.setLife(new) }
        }
    }

    private func applyInstant(_ new: Life) {
        timers.removeAll(); pendingSwap = nil; fadeState = .none; fade = 1
        life = new; isWalking = false; perched = false
        character.clear(track: 1, mix: 0); character.clear(track: 2, mix: 0)
        mood = .idle
        switch new {
        case .awake:
            character.applySkins(Self.awakeSkins)
            renderer?.setFrameTarget(awakeRect, animated: false)
        case .resting:
            character.applySkins(Self.sofaSkins)
            renderer?.setFrameTarget(Self.sofaRect, animated: false)
        case .sleeping:
            character.applySkins(Self.sleepSkins)
            renderer?.setFrameTarget(Self.sleepRect, animated: false)
        }
        character.set(idleName, track: 0, loop: true, mix: 0)
        if new == .sleeping { character.clear(track: 3, mix: 0) } else { character.set("emoji_front_blink", track: 3, loop: true, mix: 0) }
        rollFidget()
    }

    private func goToSleep() {
        life = .sleeping
        stopTalking(); mood = .idle; isWalking = false
        character.clear(track: 1, mix: 0.2)
        swapSkins(Self.sleepSkins) { [weak self] in
            guard let self else { return }
            self.character.clear(track: 3, mix: 0)
            self.character.set("sleep_pajamas_lie_down", track: 0, loop: false, mix: 0)
            self.character.queue(self.idleName, track: 0, loop: true)
        }
        after(0.8) { [weak self] in self?.renderer?.setFrameTarget(Self.sleepRect, animated: true) }
        rollFidget()
    }

    private func wakeFromSleep() {
        life = .awake
        character.set("emoji_front_blink", track: 3, loop: true, mix: 0.3)
        character.set("sleep_pajamas_stand_up", track: 0, loop: false, mix: 0.2)
        character.queue("stand_pajamas_idle", track: 0, loop: true)
        renderer?.setFrameTarget(awakeRect, animated: true)
        after(character.duration(of: "sleep_pajamas_stand_up") + 0.3) { [weak self] in
            guard let self, self.life == .awake else { return }
            self.swapSkins(Self.awakeSkins) { [weak self] in
                guard let self else { return }
                self.character.set(self.idleName, track: 0, loop: true, mix: 0)
            }
        }
        rollFidget()
    }

    private func goToRest() {
        life = .resting
        mood = .idle; isWalking = false
        character.applySkins(Self.sofaSkins)
        character.set("stand_casual_to_sofa", track: 0, loop: false, mix: 0.25)
        character.queue(idleName, track: 0, loop: true)
        after(2.0) { [weak self] in self?.renderer?.setFrameTarget(Self.sofaRect, animated: true) }
        rollFidget()
    }

    private func leaveRest() {
        life = .awake
        character.set("sit_casual_get_off_sofa", track: 0, loop: false, mix: 0.25)
        character.queue(idleName, track: 0, loop: true)
        after(0.6) { [weak self] in self?.renderer?.setFrameTarget(self?.awakeRect ?? .zero, animated: true) }
        after(character.duration(of: "sit_casual_get_off_sofa") + 0.4) { [weak self] in
            guard let self, self.life == .awake else { return }
            self.swapSkins(Self.awakeSkins) { [weak self] in
                guard let self else { return }
                self.character.set(self.idleName, track: 0, loop: true, mix: 0)
            }
        }
        rollFidget()
    }

    // MARK: Moods & speech

    func setMood(_ new: Mood) {
        guard new != .speaking, life != .sleeping else { return }
        mood = new
        expressionAge = 0
        idleClock = 0
        guard new != .idle, let look = Self.looks[new] else { clearExpression(); return }
        if let face = look.faces.randomElement() { character.set(face, track: 1, loop: false, mix: 0.2) }
        if life == .awake, !perched, !isWalking, let body = look.bodies.randomElement() { playBody(body) }
    }

    private func clearExpression() {
        mood = .idle
        character.clear(track: 1, mix: 0.3)
        idleClock = 0
    }

    func speak(characters: Int) {
        guard life != .sleeping else { return }
        talkRemaining = max(1.5, Float(characters) * 0.07)
        idleClock = 0
        let sad = (mood == .sad)
        character.set(sad ? "talk_sad_long" : "talk_happy_long", track: 2, loop: true, mix: 0.15)
    }

    func stopTalking() { talkRemaining = 0; character.clear(track: 2, mix: 0.15) }

    // MARK: Body

    func playBody(_ name: String, loop: Bool = false) {
        character.set(name, track: 0, loop: loop, mix: 0.3)
        if !loop { character.queue(idleName, track: 0, loop: true) }
    }

    private func rollFidget() {
        idleClock = 0
        let avg = Float(Settings.shared.fidgetSeconds) * (life == .sleeping ? 2 : 1)
        nextFidget = Float.random(in: avg * 0.6...avg * 1.4)
    }

    private func fidget() {
        rollFidget()
        let list = perched ? ["sit_casual_turnhead", "sit_casual_shake_leg"] : Self.fidgets[life]
        if let n = list?.randomElement() { playBody(n) }
    }

    /// Reaction to the user clicking the character.
    func poke() {
        guard life != .sleeping else { return }
        setMood([Mood.shy, .happy, .surprised].randomElement()!)
    }

    /// Plays any animation by name on a sensible track. Returns false if it does not exist.
    func play(_ name: String) -> Bool {
        guard character.hasAnimation(name), life == .awake, !perched else { return character.hasAnimation(name) && (life == .resting || perched) && play(face: name) }
        idleClock = 0
        if name.hasPrefix("emoji_") {
            expressionAge = 0
            if mood == .idle { mood = .happy }
            character.set(name, track: 1, loop: false, mix: 0.2)
        } else if name.hasPrefix("talk_") {
            talkRemaining = max(talkRemaining, character.duration(of: name))
            character.set(name, track: 2, loop: false, mix: 0.15)
        } else {
            let loops = name.hasSuffix("_idle") || name.hasSuffix("_walk")
            playBody(name, loop: loops)
        }
        return true
    }

    /// While resting only expressions/talking are allowed.
    private func play(face name: String) -> Bool {
        if name.hasPrefix("emoji_") { character.set(name, track: 1, loop: false, mix: 0.2); expressionAge = 0; mood = .happy; return true }
        if name.hasPrefix("talk_") { character.set(name, track: 2, loop: false, mix: 0.15); return true }
        return false
    }

    // MARK: Perching on windows

    func sit() {
        perched = true; isWalking = false
        character.set("sit_casual_idle", track: 0, loop: true, mix: 0.45)
        rollFidget()
    }

    func standUp() {
        guard perched else { return }
        perched = false
        character.set("stand_casual_idle", track: 0, loop: true, mix: 0.35)
        rollFidget()
    }

    func startFalling() {
        guard life == .awake else { return }
        perched = false; isWalking = false
        stopTalking()
        character.set("stand_casual_falling", track: 0, loop: true, mix: 0.1)
    }

    func landed() {
        isDragged = false
        guard life == .awake else { return }
        playBody("stand_casual_falled")
        character.set("emoji_surprise_2", track: 1, loop: false, mix: 0.2)
        mood = .surprised; expressionAge = 0
    }

    // MARK: Touch reactions (body parts, as in the original app)

    var figureRect: CGRect { awakeRect }

    private static let touchFaces: [BodyPart: [String]] = [
        .head: ["emoji_smile_1", "emoji_smile_2"], .face: ["emoji_surprise_1", "emoji_awkward_1"],
        .chest: ["emoji_surprise_2", "emoji_angry_1"], .hand: ["emoji_smile_3", "emoji_smile_4"],
        .skirt: ["emoji_angry_1", "emoji_wronged_1"], .leg: ["emoji_surprise_3", "emoji_daze_1"],
    ]
    private static let touchBodies: [BodyPart: [String]] = [
        .head: ["stand_casual_rub_head", "stand_casual_shy_giggle"], .face: ["stand_casual_blush", "stand_casual_pucker"],
        .chest: ["stand_casual_tense", "stand_casual_fake_angry"], .hand: ["stand_casual_greet", "stand_casual_lazy_wave", "stand_casual_clap"],
        .skirt: ["stand_casual_tense", "stand_casual_pout"], .leg: ["stand_casual_tense", "stand_casual_squint"],
    ]

    func react(to part: BodyPart, intensity: Int) {
        guard life != .sleeping else { return }
        let annoyed = intensity >= 3
        let face = annoyed ? ["emoji_angry_1", "emoji_angry_2", "emoji_wronged_2"].randomElement()! : Self.touchFaces[part]!.randomElement()!
        character.set(face, track: 1, loop: false, mix: 0.15)
        mood = part.mood(intensity: intensity)
        expressionAge = 0
        idleClock = 0
        guard life == .awake, !isWalking else { return }
        if perched {
            playBody(["sit_casual_turnhead", "sit_casual_shake_leg"].randomElement()!)
        } else {
            playBody(annoyed ? ["stand_casual_fake_angry", "stand_casual_pout"].randomElement()! : Self.touchBodies[part]!.randomElement()!)
        }
    }

    func reactToPet() {
        guard life != .sleeping else { return }
        character.set("emoji_smile_2", track: 1, loop: false, mix: 0.2)
        mood = .happy; expressionAge = 0; idleClock = 0
        if life == .awake && !perched && !isWalking { playBody("stand_casual_happy_sigh") }
    }

    func reactToRub() {
        guard life != .sleeping else { return }
        character.set("emoji_smile_5", track: 1, loop: false, mix: 0.2)
        mood = .shy; expressionAge = 0; idleClock = 0
        if life == .awake && !perched && !isWalking { playBody("stand_casual_shy_giggle") }
    }

    func worldMotion(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, air: CGFloat) {
        character.applyWorldMotion(dx: Float(dx), dy: Float(dy), vx: Float(vx), vy: Float(vy), air: Float(air))
    }

    private(set) var isDragged = false

    func startDragged() {
        guard life == .awake else { return }
        isDragged = true
        perched = false
        stopTalking()
        character.set("stand_casual_falling", track: 0, loop: true, mix: 0.15)   // dangling while carried
    }

    func stopDragged() {
        guard isDragged else { return }
        isDragged = false
        character.set(idleName, track: 0, loop: true, mix: 0.3)
    }

    func sleepMumble() {
        if life == .sleeping { playBody("sleep_pajamas_mumble") }
    }

    // MARK: Moving
    // Lilith's left/right "walk" animations belong to her walk-off-and-hide routine, so she doesn't walk to get
    // around: the window fades her out and back in at the new spot instead (see CompanionWindow.teleport).

    var walksWhenMoving: Bool { false }
    func startWalk(toLeft: Bool) {}
    func endWalk(toLeft: Bool) {}

    // Her walks are for leaving and coming back: sent away she walks off the screen, called she walks back in
    // and turns to the front (the "walkend" animations).
    var canTravelWalk: Bool { life == .awake }
    func startTravelWalk(toLeft: Bool) {
        guard life == .awake else { return }
        stopTalking()
        isWalking = true
        character.set(toLeft ? "left_casual_walk" : "right_casual_walk", track: 0, loop: true, mix: 0.25)
    }
    func endTravelWalk(toLeft: Bool) {
        isWalking = false
        idleClock = 0
        guard life == .awake else { return }
        let end = toLeft ? "left_casual_walkend" : "right_casual_walkend"
        character.set(end, track: 0, loop: false, mix: 0.2)
        character.queue(idleName, track: 0, loop: true)
        mood = .idle
        // Blink again once she has turned to the front.
        after(character.duration(of: end) * 0.8) { [weak self] in
            guard let self, self.life == .awake, !self.isWalking else { return }
            self.character.set("emoji_front_blink", track: 3, loop: true, mix: 0.2)
        }
    }
}
