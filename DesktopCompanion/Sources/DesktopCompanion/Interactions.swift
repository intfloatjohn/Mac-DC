import Foundation

/// Touch handling, modelled on the original Lilith app: each body part has its own reaction; repeated pokes
/// escalate (shy → annoyed); the third quick click brings up small talk or opens the chat bubble; clicks while she
/// sleeps make her mumble until enough of them wake her (she dozes off again a few minutes after you stop).
@MainActor
final class Interactions {
    private let window: CompanionWindow
    private let agent: AgentController
    private let routines: Routines
    /// Opens the daily-chat bubble with a prompt line (provided by the app delegate).
    var openChat: ((String) -> Void)?

    private var clicks: [Date] = []
    private var sleepClicks: [Date] = []
    private let pokeWindow: TimeInterval = 5
    private let sleepWakeClicks = 3
    private let sleepWakeWindow: TimeInterval = 6

    init(window: CompanionWindow, agent: AgentController, routines: Routines) {
        self.window = window
        self.agent = agent
        self.routines = routines
    }

    private var rig: CompanionRig { window.director }

    private let log = ProcessInfo.processInfo.environment["COMPANION_TOUCH_LOG"] != nil
    private func note(_ s: String) { if log { print("touch:", s); fflush(stdout) } }

    func touch(_ part: BodyPart) {
        note(part.rawValue)
        routines.noteInteraction()
        if routines.life == .sleeping { sleepClick(); return }
        if window.isChatting || window.isAsking {            // chatting: react, but keep the conversation in the bubble
            rig.react(to: part, intensity: 1)
            return
        }
        guard Settings.shared.clickReactions else { return }
        let now = Date()
        clicks = clicks.filter { now.timeIntervalSince($0) < pokeWindow } + [now]
        let n = clicks.count

        if n == 3 && routines.life == .awake {               // she wants to talk
            if Double.random(in: 0..<1) < 0.45 || agent.isBusy { inviteChat() } else { smallTalk() }
            return
        }
        let intensity = n <= 2 ? n : (n >= 5 ? 3 : 2)
        rig.react(to: part, intensity: intensity)
        window.say(ReactionLines.line(for: part, intensity: intensity), mood: part.mood(intensity: intensity))
        if n >= 6 { clicks.removeAll() }                     // after a proper telling-off, start over
    }

    func pet() {
        note("pet")
        routines.noteInteraction()
        if routines.life == .sleeping { sleepClick(); return }
        rig.reactToPet()
        if !window.isChatting && !window.isAsking { window.say(ReactionLines.pet.randomElement()!, mood: .happy) }
    }

    func rub() {
        note("rub")
        routines.noteInteraction()
        if routines.life == .sleeping { sleepClick(); return }
        rig.reactToRub()
        if !window.isChatting && !window.isAsking { window.say(ReactionLines.rub.randomElement()!, mood: .shy) }
    }

    // MARK: Sleep

    private func sleepClick() {
        let now = Date()
        sleepClicks = sleepClicks.filter { now.timeIntervalSince($0) < sleepWakeWindow } + [now]
        if sleepClicks.count >= sleepWakeClicks {
            sleepClicks.removeAll()
            routines.interactionWake()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.window.say(ReactionLines.wakeUp.randomElement()!, mood: .sleepy)
            }
        } else {
            rig.sleepMumble()
            window.say(ReactionLines.sleepMumble.randomElement()!, mood: .sleepy)
        }
    }

    // MARK: Talking

    private func inviteChat() {
        note("chat bubble")
        clicks.removeAll()
        openChat?(ReactionLines.chatInvite.randomElement()!)
    }

    /// A spontaneous line from the AI (with context: time, what you're doing); a built-in line if it can't answer.
    private func smallTalk() {
        note("small talk")
        clicks.removeAll()
        rig.setMood(.happy)
        Task { @MainActor in
            let ok = await agent.send("[The user clicked you a few times to get your attention. Say ONE short, natural line of small talk with `say`: a question or a remark that fits the time of day or what they are doing. Don't mention the clicking.]",
                                      silentOnError: true)
            if !ok { window.say(ReactionLines.smallTalk.randomElement()!, mood: .happy) }
        }
    }
}
