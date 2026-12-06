#if canImport(CLive2D)
import AppKit
import CLive2D

/// Behaviour for a Live2D model. Live2D models have idle/tap motions and expressions rather than a full body
/// animation set, so moods map to expressions (by name) or tap motions, talking drives the lip-sync parameter,
/// the eyes and head follow the mouse, and sleeping/resting/walking/falling are done with parameter offsets.
final class Live2DDirector: CompanionRig {
    private let renderer: Live2DRenderer
    private var m: OpaquePointer { renderer.model }
    private weak var host: CharacterHost?

    private(set) var mood = Mood.idle
    private(set) var life = Life.awake
    private(set) var isWalking = false
    private(set) var perched = false
    var tint: Daylight.RGB = (1, 1, 1)

    private var awakeRect = CGRect.zero
    private let groups: [(name: String, count: Int)]
    private let actionGroups: [String]        // non-idle groups, e.g. TapBody
    private let expressions: [String]
    private let neutralExpression: String?
    private var moodExpression: [Mood: String] = [:]
    private var poseExpressions: [String] = []
    private var effectExpressions: [String] = []

    /// Procedural reaction: a parameter swinging with a decaying envelope (nod, head shake, tilt, bounce…).
    private struct Wiggle { var param: String; var amplitude: Float; var frequency: Float; var duration: Float; var age: Float = 0; var oneSided = false }
    private var wiggles: [Wiggle] = []
    private var petEyes: Float = 0

    private var time: Float = 0
    private var talkRemaining: Float = 0
    private var expressionAge: Float = 0
    private var idleClock: Float = 0
    private var nextFidget: Float = 30
    private var sleepW: Float = 0, restW: Float = 0, fallW: Float = 0, walkW: Float = 0
    private var falling = false
    private var swayX: Float = 0, swayY: Float = 0
    private var fade: Float = 1

    init(renderer: Live2DRenderer) {
        self.renderer = renderer
        groups = renderer.motionGroups
        actionGroups = groups.filter { !$0.name.lowercased().contains("idle") && $0.count > 0 }.map(\.name)
        expressions = renderer.expressionNames
        // Names are matched without ".exp3.json" and in English, Chinese and Japanese.
        func key(_ n: String) -> String { n.lowercased().replacingOccurrences(of: ".exp3.json", with: "").replacingOccurrences(of: ".exp3", with: "") }
        neutralExpression = expressions.first { ["normal", "neutral", "default", "默认", "普通", "通常", "无表情", "無表情"].contains(key($0)) }
        let keywords: [Mood: [String]] = [
            .happy: ["smile", "happy", "joy", "laugh", "glad", "笑", "开心", "高兴", "喜", "星星", "星", "爱心", "嬉", "笑顔"],
            .sad: ["sad", "cry", "tear", "泪", "哭", "伤心", "悲", "涙", "泣"],
            .angry: ["angry", "anger", "mad", "生气", "怒", "愤", "黑脸", "黑"],
            .surprised: ["surprise", "shock", "惊", "吃惊", "驚", "汗"],
            .shy: ["blush", "shy", "embarrass", "脸红", "害羞", "羞", "照れ", "赤面"],
            .sleepy: ["sleep", "tired", "drowsy", "困", "眠", "睡"],
            .thinking: ["think", "doubt", "confus", "question", "思考", "疑问", "问号", "困惑"],
        ]
        for (mood, words) in keywords {
            if let e = expressions.first(where: { name in words.contains { key(name).contains($0) } }) { moodExpression[mood] = e }
        }
        // Pose toggles (e.g. 姿势1 = both hands clasped) act as gestures; glow/leaf/star overlays as little effects.
        poseExpressions = expressions.filter { n in ["姿势", "姿勢", "pose", "ポーズ", "动作", "手势", "gesture"].contains { key(n).contains($0) } }
        effectExpressions = expressions.filter { n in ["发光", "光", "叶", "glow", "leaf", "sparkle", "キラ"].contains { key(n).contains($0) } }
        rollFidget()
    }

    var animationNames: [String] {
        groups.flatMap { g in (0..<g.count).map { "motion/\(g.name)/\($0)" } } + expressions.map { "expression/\($0)" }
    }

    /// Live2D characters don't sit on windows (no sit pose), so these only satisfy the protocol.
    var seatPoint: CGPoint { CGPoint(x: awakeRect.midX, y: awakeRect.minY) }
    var sitTop: CGFloat { awakeRect.maxY }
    var canPerch: Bool { false }
    var walksWhenMoving: Bool { true }
    var effectivePosture: Posture { Posture() }
    func applyPosture(_ p: Posture) {}

    func attach(renderer: CharacterRenderer, host: CharacterHost) {
        if awakeRect == .zero { awakeRect = renderer.bounds }
        self.host = host
    }

    // MARK: Per frame

    func tick(_ dt: Float) {
        time += dt
        func approach(_ v: inout Float, _ target: Float, _ speed: Float) { v += (target - v) * min(1, dt * speed) }
        approach(&sleepW, life == .sleeping ? 1 : 0, 1.2)
        approach(&restW, life == .resting ? 1 : 0, 1.5)
        approach(&walkW, isWalking ? 1 : 0, 5)
        approach(&fallW, falling ? 1 : 0, 8)

        // Talking: a syllable-like mouth movement.
        var lip: Float = 0
        if talkRemaining > 0 {
            talkRemaining -= dt
            lip = abs(sin(time * 9.5)) * (0.55 + 0.45 * sin(time * 2.7 + 1)) + 0.1
        }
        l2d_set_lipsync(m, max(0, min(1, lip * 1.5)))

        // Eyes: closed asleep, heavy while resting, wide while falling.
        if sleepW > 0.01 { l2d_set_eyes(m, 0, sleepW) }
        else if fallW > 0.01 { l2d_set_eyes(m, 1.2, fallW) }
        else if restW > 0.01 { l2d_set_eyes(m, 0.65, restW * 0.8) }
        else { l2d_set_eyes(m, 1, 0) }

        // Head/body offsets: sleepy tilt, walking waddle, falling flail.
        l2d_clear_offsets(m)
        var extra: [String: Float] = [:]
        wiggles = wiggles.compactMap { w in
            var w = w
            w.age += dt
            guard w.age < w.duration else { return nil }
            let env = sin(min(1, w.age / w.duration) * .pi)                  // ease in and out
            let wave = w.oneSided ? abs(sin(w.age * w.frequency * 2 * .pi)) : sin(w.age * w.frequency * 2 * .pi)
            extra[w.param, default: 0] += w.amplitude * env * (w.frequency == 0 ? 1 : wave)
            return w
        }
        petEyes = max(0, petEyes - dt)
        let waddle = sin(time * 8)
        l2d_add_offset(m, "ParamAngleZ", sleepW * 12 + walkW * waddle * 5 + fallW * sin(time * 20) * 8)
        l2d_add_offset(m, "ParamAngleY", -sleepW * 15 + fallW * 20)
        l2d_add_offset(m, "ParamBodyAngleZ", walkW * waddle * 6 + sleepW * 4)
        l2d_add_offset(m, "ParamBodyAngleY", walkW * abs(waddle) * 4)
        l2d_add_offset(m, "ParamBodyAngleX", swayX * 10)            // leaning into / away from the motion
        l2d_add_offset(m, "ParamAngleX", swayX * 12)
        l2d_add_offset(m, "ParamAngleY", swayY * 8 + (extra.removeValue(forKey: "ParamAngleY") ?? 0))
        for (param, value) in extra {   // remaining reaction offsets (ParamAngleX/Z, ParamBodyAngle…)
            let base: Float = param == "ParamAngleZ" ? sleepW * 12 + walkW * waddle * 5 + fallW * sin(time * 20) * 8 : 0
            l2d_add_offset(m, param, base + value)
        }
        if petEyes > 0 && sleepW < 0.01 { l2d_set_eyes(m, 0.35, min(1, petEyes) * 0.8) }   // content, half-closed eyes

        // Look at the mouse pointer (awake only).
        if life != .sleeping, let host {
            let head = host.screenPoint(model: CGPoint(x: awakeRect.midX, y: awakeRect.minY + awakeRect.height * 0.85))
            let mouse = NSEvent.mouseLocation
            let k: CGFloat = 350
            l2d_set_look(m, Float(max(-1, min(1, (mouse.x - head.x) / k))), Float(max(-1, min(1, (mouse.y - head.y) / k))))
        } else {
            l2d_set_look(m, 0, 0)
        }

        renderer.modelColor = SIMD4(tint.r * (1 - sleepW * 0.15), tint.g * (1 - sleepW * 0.15), tint.b * (1 - sleepW * 0.1), fade)

        if mood != .idle && talkRemaining <= 0 {
            expressionAge += dt
            if expressionAge > 7 { clearExpression() }
        }
        if mood == .idle && talkRemaining <= 0 && !isWalking && life != .sleeping && Settings.shared.fidgets {
            idleClock += dt
            if idleClock >= nextFidget { rollFidget(); if life == .awake { playAction() } }
        }
    }

    // MARK: Moods & speech

    func setMood(_ new: Mood) {
        guard new != .speaking, life != .sleeping else { return }
        mood = new
        expressionAge = 0
        idleClock = 0
        if new == .idle { clearExpression(); return }
        if let e = moodExpression[new] {
            l2d_set_expression(m, e)
        } else if [.happy, .surprised, .shy].contains(new) && life == .awake && !perched {
            playAction()
        }
    }

    private func clearExpression() {
        mood = .idle
        if let n = neutralExpression { l2d_set_expression(m, n) } else { l2d_set_expression(m, nil) }
    }

    func speak(characters: Int) {
        guard life != .sleeping else { return }
        talkRemaining = max(1.5, Float(characters) * 0.07)
        idleClock = 0
    }

    func stopTalking() { talkRemaining = 0 }

    var figureRect: CGRect { awakeRect }

    func react(to part: BodyPart, intensity: Int) {
        guard life != .sleeping else { return }
        let md = part.mood(intensity: intensity)
        mood = md; expressionAge = 0; idleClock = 0
        // Every part gets a visible move, even on models without any motions.
        switch (part, intensity >= 3) {
        case (_, true):     wiggle("ParamAngleX", 14, 3.2, 0.9)                                   // annoyed head shake
        case (.head, _):    wiggle("ParamAngleY", -10, 0, 0.7)                                    // little nod
        case (.face, _):    wiggle("ParamAngleZ", -12, 0, 1.6); wiggle("ParamEyeBallX", 0.8, 0, 1.6)   // shy tilt, looks away
        case (.chest, _):   wiggle("ParamBodyAngleY", -8, 0, 1.0); wiggle("ParamAngleY", 10, 0, 1.0)  // leans back
        case (.hand, _):    wiggle("ParamBodyAngleZ", 6, 2.2, 1.2)                                // happy sway
        case (.skirt, _):   wiggle("ParamAngleX", 10, 2.6, 0.8); wiggle("ParamBodyAngleZ", -5, 0, 0.8)
        case (.leg, _):     wiggle("ParamBodyAngleY", 6, 2.5, 0.8, oneSided: true)               // startled hop
        }
        if part == .hand, intensity < 3, let pose = poseExpressions.randomElement() {
            l2d_set_expression(m, pose)                                                            // a hand gesture
        } else if let e = moodExpression[md] {
            l2d_set_expression(m, e)
        }
        // A motion named after the part (e.g. "TapHead") if the model has one, else any tap/action motion.
        if let g = groups.first(where: { $0.name.lowercased().contains(part.rawValue) && $0.count > 0 }) {
            _ = l2d_start_motion(m, g.name, Int32.random(in: 0..<Int32(g.count)), 2)
        } else if life == .awake && !actionGroups.isEmpty {
            playAction()
        }
    }

    func reactToPet() {
        guard life != .sleeping else { return }
        mood = .happy; expressionAge = 0; idleClock = 0
        petEyes = 2.2
        wiggle("ParamAngleZ", 8, 0, 2.2); wiggle("ParamAngleY", -6, 0, 2.2)
        if let e = moodExpression[.shy] ?? moodExpression[.happy] { l2d_set_expression(m, e) }
    }

    func reactToRub() {
        guard life != .sleeping else { return }
        mood = .shy; expressionAge = 0; idleClock = 0
        petEyes = 1.5
        wiggle("ParamAngleX", 8, 3.5, 1.4); wiggle("ParamAngleZ", 5, 3.5, 1.4)
        if let e = moodExpression[.happy] ?? moodExpression[.shy] { l2d_set_expression(m, e) }
    }

    private func wiggle(_ param: String, _ amplitude: Float, _ frequency: Float, _ duration: Float, oneSided: Bool = false) {
        wiggles.removeAll { $0.param == param }
        wiggles.append(Wiggle(param: param, amplitude: amplitude, frequency: frequency, duration: duration, oneSided: oneSided))
    }

    func poke() {
        guard life != .sleeping else { return }
        if let e = moodExpression[.shy] ?? moodExpression[.happy] { l2d_set_expression(m, e); mood = .shy; expressionAge = 0 }
        playAction()
    }

    /// "motion/<Group>/<index>" or "expression/<name>" (see animationNames).
    func play(_ name: String) -> Bool {
        let parts = name.split(separator: "/", maxSplits: 2).map(String.init)
        if parts.count == 2, parts[0] == "expression", expressions.contains(parts[1]) {
            l2d_set_expression(m, parts[1]); mood = .happy; expressionAge = 0
            return true
        }
        if parts.count == 3, parts[0] == "motion", let i = Int(parts[2]), groups.contains(where: { $0.name == parts[1] && i < $0.count }) {
            idleClock = 0
            return l2d_start_motion(m, parts[1], Int32(i), 2) != 0
        }
        return false
    }

    private func playAction() {
        if actionGroups.isEmpty {   // no motions in this model: a gesture, an effect, or a little bounce
            if let e = (poseExpressions + effectExpressions).randomElement(), Bool.random() { l2d_set_expression(m, e); expressionAge = 0; if mood == .idle { mood = .happy } }
            else { wiggle("ParamBodyAngleZ", 5, 1.6, 1.4); wiggle("ParamAngleZ", -6, 0, 1.4) }
            return
        }
        guard let g = actionGroups.randomElement(), let count = groups.first(where: { $0.name == g })?.count, count > 0 else { return }
        _ = l2d_start_motion(m, g, Int32.random(in: 0..<Int32(count)), 2)
    }

    private func rollFidget() {
        idleClock = 0
        let avg = Float(Settings.shared.fidgetSeconds) * 1.5
        nextFidget = Float.random(in: avg * 0.6...avg * 1.4)
    }

    // MARK: Movement & perching

    func worldMotion(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, air: CGFloat) {
        // Speeds in model units/s; Live2D models are ~1–2 units tall, so ~3 units/s is a brisk drag.
        let k = Float(air) * 4 * Float(Settings.shared.swing)
        l2d_set_physics_wind(m, max(-3, min(3, -Float(vx) * 0.4 * k)), max(-3, min(3, -Float(vy) * 0.4 * k)))
        let r = Float(Settings.shared.swing) * 2
        swayX += (max(-0.6, min(0.6, -Float(vx) * 0.25 * r)) - swayX) * 0.08
        swayY += (max(-0.6, min(0.6, -Float(vy) * 0.25 * r)) - swayY) * 0.08
    }

    func startDragged() { falling = true; stopTalking() }
    func stopDragged() { falling = false }

    func startWalk(toLeft: Bool) { if life == .awake { isWalking = true } }
    func endWalk(toLeft: Bool) { isWalking = false; idleClock = 0 }
    func sit() {}
    func standUp() { perched = false }
    func startFalling() { perched = false; isWalking = false; falling = true; stopTalking() }
    func landed() {
        falling = false
        if let e = moodExpression[.surprised] { l2d_set_expression(m, e) }
        mood = .surprised; expressionAge = 0
        playAction()
    }

    // MARK: Life

    func setLife(_ new: Life, instant: Bool) {
        life = new
        isWalking = false
        perched = false
        if new == .sleeping { stopTalking(); clearExpression() }
        if instant {
            sleepW = new == .sleeping ? 1 : 0
            restW = new == .resting ? 1 : 0
        }
        rollFidget()
    }
}
#endif
