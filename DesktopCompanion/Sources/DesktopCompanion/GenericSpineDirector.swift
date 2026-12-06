import Foundation
import CoreGraphics
import CSpine

/// Behaviour for an imported Spine model. Animations are picked by name: "idle", "walk"/"run", "talk"/"speak",
/// mood words ("happy", "sad", "angry", …), "sleep", "sit"/"rest", "blink". Anything else becomes an idle fidget.
/// Imported Spine models don't sit on windows (no known sit pose).
final class GenericSpineDirector: CompanionRig {
    let character: SpineCharacter
    private weak var renderer: CharacterRenderer?
    private(set) var mood = Mood.idle
    private(set) var life = Life.awake
    private(set) var isWalking = false
    private(set) var perched = false
    var tint: Daylight.RGB = (1, 1, 1)
    private var awakeRect = CGRect.zero

    private let names: [String]
    private let idle: String?
    private let walk: String?
    private let talk: String?
    private let sleep: String?
    private let rest: String?
    private let blink: String?
    private var moodAnimations: [Mood: [String]] = [:]
    private let fidgets: [String]

    private var talkRemaining: Float = 0
    private var expressionAge: Float = 0
    private var idleClock: Float = 0
    private var nextFidget: Float = 30

    init(character: SpineCharacter) {
        self.character = character
        let all = character.animationNames
        names = all
        let find = { (words: [String]) -> [String] in all.filter { n in words.contains { n.lowercased().contains($0) } } }
        idle = find(["idle"]).first ?? find(["stand", "breath"]).first ?? all.first
        walk = find(["walk"]).first ?? find(["run", "move"]).first
        talk = find(["talk", "speak", "say", "mouth"]).first
        sleep = find(["sleep"]).first
        rest = find(["sit", "rest"]).first
        blink = find(["blink"]).first
        let words: [Mood: [String]] = [
            .happy: ["happy", "smile", "joy", "laugh", "clap", "greet", "wave", "cheer"], .sad: ["sad", "cry"],
            .angry: ["angry", "mad", "rage"], .surprised: ["surprise", "shock", "jump"], .shy: ["shy", "blush"],
            .sleepy: ["yawn", "tired", "drowsy"], .thinking: ["think", "ponder"],
        ]
        var moods: [Mood: [String]] = [:]
        for (m, w) in words { let found = find(w); if !found.isEmpty { moods[m] = found } }
        let reserved = Set([idle, walk, talk, sleep, rest, blink].compactMap { $0 } + moods.values.flatMap { $0 })
        fidgets = all.filter { n in !reserved.contains(n) && !["death", "dead", "die", "hit", "hurt", "portal", "shoot"].contains { n.lowercased().contains($0) } }

        moodAnimations = moods
        // Skins: the default skin plus the first named skin, if any.
        let skins = character.skinNames
        character.applySkins(skins.count > 1 ? ["default", skins.first { $0 != "default" }!].filter { skins.contains($0) } : skins)
        if let idle { character.set(idle, track: 0, loop: true, mix: 0) }
        if let blink { character.set(blink, track: 2, loop: true, mix: 0) }
        rollFidget()
    }

    var animationNames: [String] { names }
    var seatPoint: CGPoint { CGPoint(x: awakeRect.midX, y: awakeRect.minY) }
    var sitTop: CGFloat { awakeRect.maxY }
    var canPerch: Bool { false }
    var figureRect: CGRect { awakeRect }
    var walksWhenMoving: Bool { true }
    var effectivePosture: Posture { Posture() }
    func applyPosture(_ p: Posture) {}

    func attach(renderer: CharacterRenderer, host: CharacterHost) {
        self.renderer = renderer
        if awakeRect == .zero { awakeRect = renderer.bounds }
    }

    private var idleName: String? {
        switch life {
        case .awake: return idle
        case .resting: return rest ?? idle
        case .sleeping: return sleep ?? idle
        }
    }

    func tick(_ dt: Float) {
        let dim: Float = life == .sleeping ? 0.85 : 1
        character.skeleton.pointee.color = spColor(r: tint.r * dim, g: tint.g * dim, b: tint.b * dim, a: 1)
        if talkRemaining > 0 {
            talkRemaining -= dt
            if talkRemaining <= 0, talk != nil { character.clear(track: 1, mix: 0.2) }
        }
        if mood != .idle && talkRemaining <= 0 {
            expressionAge += dt
            if expressionAge > 7 { mood = .idle }
        }
        if mood == .idle && talkRemaining <= 0 && !isWalking && life == .awake && Settings.shared.fidgets && !fidgets.isEmpty {
            idleClock += dt
            if idleClock >= nextFidget { rollFidget(); playOnce(fidgets.randomElement()!) }
        }
    }

    private func playOnce(_ name: String) {
        character.set(name, track: 0, loop: false, mix: 0.25)
        if let i = idleName { character.queue(i, track: 0, loop: true) }
    }

    private func rollFidget() {
        idleClock = 0
        let avg = Float(Settings.shared.fidgetSeconds)
        nextFidget = Float.random(in: avg * 0.6...avg * 1.4)
    }

    func setMood(_ new: Mood) {
        guard new != .speaking, life == .awake else { return }
        mood = new
        expressionAge = 0
        idleClock = 0
        if let a = moodAnimations[new]?.randomElement(), !isWalking { playOnce(a) }
    }

    func speak(characters: Int) {
        guard life != .sleeping else { return }
        talkRemaining = max(1.5, Float(characters) * 0.07)
        if let talk { character.set(talk, track: 1, loop: true, mix: 0.15) }
    }

    func stopTalking() { talkRemaining = 0; if talk != nil { character.clear(track: 1, mix: 0.15) } }

    func poke() { setMood([Mood.happy, .surprised, .shy].first { moodAnimations[$0] != nil } ?? .happy) }

    func play(_ name: String) -> Bool {
        guard names.contains(name) else { return false }
        idleClock = 0
        if name == idle || name == walk || name == sleep || name == rest { character.set(name, track: 0, loop: true, mix: 0.25) }
        else { playOnce(name) }
        return true
    }

    func startWalk(toLeft: Bool) {
        guard life == .awake else { return }
        isWalking = true
        if let walk { character.set(walk, track: 0, loop: true, mix: 0.2) }
        character.skeleton.pointee.scaleX = toLeft ? -abs(character.skeleton.pointee.scaleX) : abs(character.skeleton.pointee.scaleX)
    }

    func endWalk(toLeft: Bool) {
        isWalking = false
        character.skeleton.pointee.scaleX = abs(character.skeleton.pointee.scaleX)
        if let i = idleName { character.set(i, track: 0, loop: true, mix: 0.25) }
    }

    func worldMotion(dx: CGFloat, dy: CGFloat, vx: CGFloat, vy: CGFloat, air: CGFloat) {
        character.applyWorldMotion(dx: Float(dx), dy: Float(dy), vx: Float(vx), vy: Float(vy), air: Float(air))
    }
    func startDragged() { setMood(.surprised) }

    func sit() {}
    func standUp() {}
    func startFalling() { isWalking = false }
    func landed() { setMood(.surprised) }

    func setLife(_ new: Life, instant: Bool) {
        life = new
        isWalking = false
        stopTalking()
        if let i = idleName { character.set(i, track: 0, loop: true, mix: instant ? 0 : 0.4) }
        rollFidget()
    }
}
