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

    private var walkLeft: String?
    private var walkRight: String?

    /// Lower-case words of an animation name ("movement/idle-front" → movement, idle, front).
    private static func words(_ name: String) -> [String] {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    init(character: SpineCharacter) {
        self.character = character
        let all = character.animationNames
        names = all
        let negative: Set<String> = ["death", "dead", "die", "dies", "hit", "hurt", "damage", "ko", "defeat"]
        let usable = all.filter { Set(Self.words($0)).isDisjoint(with: negative) }
        func having(_ wanted: Set<String>, in list: [String]? = nil) -> [String] {
            (list ?? usable).filter { !Set(Self.words($0)).isDisjoint(with: wanted) }
        }
        /// Prefer front-facing, non-directional, shorter names.
        func best(_ list: [String]) -> String? {
            list.min { a, b in
                func score(_ n: String) -> Int {
                    let w = Set(Self.words(n))
                    return (w.contains("back") ? 30 : 0) + (w.isDisjoint(with: ["left", "right", "side"]) ? 0 : 20)
                        + (w.isDisjoint(with: ["up", "down"]) ? 0 : 10) - (w.contains("front") ? 5 : 0) + n.count
                }
                return score(a) < score(b)
            }
        }
        let walkWords: Set<String> = ["walk", "walking", "trot", "trotting", "run", "running", "jog"]
        idle = best(having(["idle", "idling"])) ?? best(having(["stand", "standing", "breath", "breathe", "breathing", "wait", "waiting"]))
            ?? best(having(["fly", "flying", "float", "floating", "hover", "hovering", "swim", "swimming"]))   // creatures that never stand still
            ?? (usable.count == 1 && !Set(Self.words(usable[0])).isDisjoint(with: walkWords) == false ? usable.first : nil)
        walk = best(having(["walk", "walking", "trot", "trotting"])) ?? best(having(["run", "running", "jog"]))
        walkLeft = having(walkWords).first { Self.words($0).contains("left") }
        walkRight = having(walkWords).first { Self.words($0).contains("right") }
        talk = best(having(["talk", "talking", "speak", "speaking", "say", "mouth"]))
        sleep = best(having(["sleep", "sleeping", "asleep"]))
        rest = best(having(["sit", "sitting", "rest", "resting"]))
        blink = best(usable.filter { $0.lowercased().contains("blink") && !$0.lowercased().contains("long") }) ?? best(having(["blink", "blinking"]))
        let moodWords: [Mood: Set<String>] = [
            .happy: ["happy", "smile", "joy", "laugh", "clap", "greet", "wave", "cheer", "hooray", "love", "excited", "hello", "dance"],
            .sad: ["sad", "cry", "crying", "sulk", "sob"], .angry: ["angry", "mad", "rage", "annoyed"],
            .surprised: ["surprise", "surprised", "shock", "shocked", "jump", "scared"], .shy: ["shy", "blush", "flushed", "fawning", "embarrassed"],
            .sleepy: ["yawn", "tired", "drowsy"], .thinking: ["think", "thinking", "ponder", "confused", "idea"],
        ]
        var moods: [Mood: [String]] = [:]
        for (m, w) in moodWords { let found = having(w); if !found.isEmpty { moods[m] = found } }
        let reserved = Set([idle, walk, walkLeft, walkRight, talk, sleep, rest, blink].compactMap { $0 } + moods.values.flatMap { $0 })
        // Idle fidgets: anything else, except other locomotion and back views.
        fidgets = usable.filter { n in
            let w = Set(Self.words(n))
            return !reserved.contains(n) && w.isDisjoint(with: walkWords) && !w.contains("back") && !w.contains("idle")
        }
        moodAnimations = moods
        let skins = character.skinNames
        character.applySkins(Self.pickSkins(skins))
        if ProcessInfo.processInfo.environment["COMPANION_RIG_LOG"] != nil {
            print("rig: idle=\(idle ?? "(setup pose)") walk=\(walk ?? "-") walkL/R=\(walkLeft ?? "-")/\(walkRight ?? "-") talk=\(talk ?? "-") sleep=\(sleep ?? "-") rest=\(rest ?? "-") blink=\(blink ?? "-")")
            print("rig: moods=\(moods.map { "\($0.key.rawValue):\($0.value.joined(separator: "/"))" }.sorted().joined(separator: " ")) fidgets=\(fidgets.joined(separator: ","))")
            print("rig: skins=\(skins.joined(separator: ",")) animations=\(all.joined(separator: ","))")
        }
        if let idle { character.set(idle, track: 0, loop: true, mix: 0) }
        if let blink { character.set(blink, track: 2, loop: true, mix: 0) }
        rollFidget()
    }

    /// Skins to combine: a "full" preset if the rig has one (e.g. "full-skins/girl"); otherwise for customization rigs
    /// ("eyes/…", "hair/…", "clothes/…") a base skin plus the first skin of each category (accessories left off);
    /// otherwise the default skin plus the first named one.
    static func pickSkins(_ skins: [String]) -> [String] {
        let named = skins.filter { $0 != "default" }
        guard !named.isEmpty else { return skins }
        if let full = named.first(where: { $0.lowercased().contains("full") }) { return ["default", full] }
        let grouped = Dictionary(grouping: named.filter { $0.contains("/") }) { String($0.split(separator: "/")[0]) }
        if grouped.count >= 2 {
            var pick = ["default"] + named.filter { !$0.contains("/") && $0.lowercased().contains("base") }
            for (group, list) in grouped.sorted(by: { $0.key < $1.key }) where !group.lowercased().contains("accessor") {
                if let first = list.sorted().first { pick.append(first) }
            }
            return pick
        }
        return ["default", named[0]]
    }

    var animationNames: [String] { names }
    var seatPoint: CGPoint { CGPoint(x: awakeRect.midX, y: awakeRect.minY) }
    var sitTop: CGFloat { awakeRect.maxY }
    var canPerch: Bool { false }
    var figureRect: CGRect { awakeRect }
    var walksWhenMoving: Bool { true }
    /// Walks off/on screen only with a real walk animation (otherwise she would slide).
    var canTravelWalk: Bool { life == .awake && (walk != nil || walkLeft != nil || walkRight != nil) }
    var effectivePosture: Posture { Posture() }
    func applyPosture(_ p: Posture) {}

    func attach(renderer: CharacterRenderer, host: CharacterHost) {
        self.renderer = renderer
        if awakeRect == .zero { awakeRect = renderer.framing.target.width > 0 ? renderer.framing.target : renderer.bounds }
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
        else { _ = spAnimationState_addEmptyAnimation(character.state, 0, 0.3, 0) }   // back to the setup pose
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
        if let directional = toLeft ? walkLeft : walkRight {          // e.g. "movement/trot-left"
            character.set(directional, track: 0, loop: true, mix: 0.2)
            return
        }
        if let walk { character.set(walk, track: 0, loop: true, mix: 0.2) }
        // Spine characters usually face right; mirror them to walk left.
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
        else { character.clear(track: 0, mix: instant ? 0 : 0.4) }
        rollFidget()
    }
}
