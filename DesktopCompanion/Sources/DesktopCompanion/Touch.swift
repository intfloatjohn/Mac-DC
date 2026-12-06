import Foundation
import CoreGraphics

/// Where the user touched the character. Mirrors the touch areas of the original Lilith app
/// (head, face, chest, hand, skirt, leg).
enum BodyPart: String, CaseIterable {
    case head, face, chest, hand, skirt, leg

    /// Classifies a hit by the name of the slot / drawable / hit area under the cursor, falling back to the height
    /// of the point within the standing figure (`figure` = model-space bounds of the standing pose).
    static func classify(name: String?, point: CGPoint, figure: CGRect) -> BodyPart {
        let f = figure.height > 0 ? (point.y - figure.minY) / figure.height : 0.5
        if let n = name?.lowercased() {
            // Bows: hair ribbons up top, the collar bow lower down.
            if n.contains("bow") && !n.contains("elbow") { return f > 0.85 ? .head : .chest }
            let table: [(BodyPart, [String])] = [
                (.face, ["face", "eye", "brow", "mouth", "nose", "cheek", "blush", "emoji", "tear", "glasses", "monocle", "lip"]),
                (.head, ["hair", "head", "hat", "ear", "horn", "beret", "plume", "crown", "ahoge"]),
                (.hand, ["hand", "arm", "finger", "sleeve", "glove", "cuff", "wrist"]),
                (.skirt, ["skirt", "shorts", "dress", "hip", "waist", "pants", "kilt"]),
                (.leg, ["leg", "thigh", "knee", "foot", "feet", "shoe", "sock", "boot", "ankle", "calf"]),
                (.chest, ["body", "chest", "neck", "collar", "tie", "torso", "breast", "bust", "ribbon"]),
            ]
            for (part, words) in table where words.contains(where: { n.contains($0) }) {
                // Long hair hanging down beside the body is not "the head": decide those spots by height instead.
                if part == .head && f < 0.72 { break }
                return part
            }
        }
        guard figure.height > 0 else { return .chest }
        switch f {
        case 0.85...: return .head
        case 0.74..<0.85: return .face
        case 0.55..<0.74: return abs(point.x - figure.midX) > figure.width * 0.22 ? .hand : .chest
        case 0.38..<0.55: return abs(point.x - figure.midX) > figure.width * 0.22 ? .hand : .skirt
        default: return .leg
        }
    }

    /// Mood used by characters without part-specific animations.
    func mood(intensity: Int) -> Mood {
        if intensity >= 3 { return .angry }
        switch self {
        case .head: return .happy
        case .face: return .shy
        case .chest: return intensity >= 2 ? .angry : .surprised
        case .hand: return .happy
        case .skirt: return intensity >= 2 ? .angry : .shy
        case .leg: return .surprised
        }
    }
}

/// Short reaction lines (written for this project; not taken from the original app).
/// `intensity`: 1 = first touch, 2 = touched again, 3 = keeps being poked.
enum ReactionLines {
    private static let lines: [BodyPart: [[String]]] = [
        .head: [["Hm? My head?", "Ehehe~", "Oh! Hi there."],
                ["You really like my hair, huh?", "Careful, you'll mess it up~"],
                ["My hair took ages this morning, you know!", "Okay, okay, I get it!"]],
        .face: [["Wah! My cheek!", "Hey, that tickles~", "Is there something on my face?"],
                ["S-stop poking my cheek...", "My face isn't a button!"],
                ["Mou! My cheeks will get puffy!", "I'm going to bite that finger~"]],
        .chest: [["Eh?!", "W-what are you doing?", "Hey!"],
                 ["Hands where I can see them!", "That's not a button either!"],
                 ["Okay, that's enough!", "Hmph. I'm keeping my eye on you."]],
        .hand: [["Want to hold hands?", "Hi~!", "High five!"],
                ["Hehe, your hand is warm.", "Shall we go somewhere together?"],
                ["You're not letting go, are you?", "Fine, I'll hold on too!"]],
        .skirt: [["Kyaa! No touching!", "H-hey! The skirt is off limits!"],
                 ["I said no!", "Do you want me to get angry?"],
                 ["That's it, I'm really mad now!", "Pervert... hmph!"]],
        .leg: [["Whoa! You almost tripped me!", "My legs? Hehe, ticklish~"],
               ["Stop that, I'll fall over!", "Are you trying to make me dance?"],
               ["I'm going to kick, you know!", "Seriously, stop~!"]],
    ]

    static func line(for part: BodyPart, intensity: Int) -> String {
        let tiers = lines[part]!
        return tiers[min(max(intensity, 1), tiers.count) - 1].randomElement()!
    }

    static let pet = ["Mmm~ that's nice...", "Ehehe, more~", "I could get used to this.", "Head pats are the best~"]
    static let rub = ["Hey, you're messing up my hair~", "Ehehe, stop it, that tickles!", "Rub rub rub~"]
    static let goodbye = ["Okay, I'll go for a little walk. Call me if you need me~", "See you soon!",
                          "I'll be nearby. Just call~", "Taking a break! Bye-bye~"]
    static let comeBack = ["You called? I'm here~", "I'm back!", "Hi again~ did you miss me?", "Here I am! What's up?"]
    static let sleepMumble = ["Mm... five more minutes...", "Zzz...", "Mnn... cake...", "...nn?"]
    static let wakeUp = ["Huh? You woke me up...", "Fwaah... what is it?", "Mm... I'm awake, I'm awake..."]
    static let chatInvite = ["Want to talk for a bit?", "Hm? You want my attention? Go on, I'm listening~",
                             "Did you need something? Tell me!", "Let's chat~ what's on your mind?"]
    static let smallTalk = ["Did you drink some water today?", "What are you working on right now?",
                            "I was just thinking about cake.", "Hey, don't forget to stretch!",
                            "It's nice being here with you.", "Got any music recommendations?"]
}
