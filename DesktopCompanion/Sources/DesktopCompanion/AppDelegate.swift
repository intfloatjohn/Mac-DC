import AppKit
import Metal
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, CompanionActions {
    let audio = AudioController()
    private var window: CompanionWindow!
    private let device = MTLCreateSystemDefaultDevice()
    private var characterObserver: NSObjectProtocol?
    private var chat: ChatPanel!
    private var agent: AgentController!
    private var routines: Routines!
    private var interactions: Interactions!
    private var settingsWindow: SettingsWindow?
    private var statusItem: NSStatusItem!
    private var topItem: NSMenuItem!
    private var perchItem: NSMenuItem!
    private var awayItem: NSMenuItem!
    private var callHotKey: GlobalHotKey?
    /// Things waiting for her to come back (a call that arrived while she was still walking off).
    private var onReturn: [() -> Void] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let device else { fatalAlert("This Mac has no Metal device."); return }
        Live2DInstaller.onModelsInstalled = { [weak self] in self?.startIfNeeded() }
        startIfNeeded()
    }

    /// Loads the chosen character, or any installed one; with none installed, offers to download or import one.
    private func startIfNeeded() {
        guard window == nil, let device else { return }
        var kit: CharacterKit?
        var firstError: Error?
        do { kit = try CharacterCatalog.make(Settings.shared.character, device: device) } catch { firstError = error }
        if kit == nil {
            for entry in CharacterCatalog.available() where entry.id != Settings.shared.character {
                if let k = try? CharacterCatalog.make(entry.id, device: device) {
                    if Settings.shared.character != CharacterCatalog.lilith || CharacterCatalog.lilithInstalled, let e = firstError {
                        notice("Could not load the chosen character, using \(k.name) instead.\n\(e)")
                    }
                    Settings.shared.character = entry.id
                    kit = k
                    break
                }
            }
        }
        guard let kit else { welcome(); return }
        start(with: kit)
    }

    /// First run without any character (e.g. a fresh clone: Lilith's art is not in the public repository).
    private func welcome() {
        NSApp.activate(ignoringOtherApps: true)
        if ProcessInfo.processInfo.environment["COMPANION_LIVE2D_AUTOACCEPT"] != nil { Live2DInstaller.run(); return }   // test hook
        let a = NSAlert()
        a.messageText = "Welcome to Mac-DC"
        a.informativeText = "No character is installed yet. You can download Live2D, which comes with free sample characters, or import your own model: a Spine 4.2 skeleton (.skel or .json with its .atlas) or a Live2D model (.model3.json)."
        a.addButton(withTitle: "Download Live2D…")
        a.addButton(withTitle: "Import Model…")
        a.addButton(withTitle: "Quit")
        switch a.runModal() {
        case .alertFirstButtonReturn: Live2DInstaller.run()
        case .alertSecondButtonReturn:
            importModel { [weak self] ok in if ok { self?.startIfNeeded() } else { self?.welcome() } }
        default: NSApp.terminate(nil)
        }
    }

    /// Lets the user pick a model file, copies it into Assets and selects it.
    func importModel(completion: ((Bool) -> Void)? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = "Choose a Spine skeleton (.skel / .json, with its .atlas next to it) or a Live2D model (.model3.json)"
        panel.allowsOtherFileTypes = true
        panel.begin { [weak self] r in
            guard r == .OK, let url = panel.url else { completion?(false); return }
            do {
                let id = try CharacterCatalog.importModel(from: url)
                Settings.shared.character = id      // switches live if a character is already running
                self?.settingsWindow?.refresh()
                completion?(true)
            } catch {
                self?.notice("Could not import that model.\n\(error)")
                completion?(false)
            }
        }
    }

    private func start(with kit: CharacterKit) {
        window = CompanionWindow(kit: kit)
        window.orderFrontRegardless()

        agent = AgentController(actions: self)
        chat = ChatPanel(store: agent.store)
        routines = Routines(window: window, agent: agent)
        routines.characterName = displayName(for: kit)
        chat.characterName = routines.characterName
        chat.onCompact = { [weak self] done in
            guard let self else { return }
            Task { @MainActor in
                let n = await self.agent.compact(keep: 6)
                done(n == nil ? "Couldn't reach the model to summarise." : n == 0 ? "Nothing to compact yet." : "Folded \(n!) messages into memory.")
            }
        }
        chat.onClear = { [weak self] everything in
            guard let self else { return }
            if everything { self.agent.store.forgetEverything() } else { self.agent.store.clearLog() }
        }
        characterObserver = NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] n in
            let key = n.userInfo?["key"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                if key == "character" { self.switchCharacter() }
                if key == "persona", let n = Persona.name(in: self.persona) { self.routines.characterName = n; self.chat.characterName = n; self.updateAwayItem() }
                if key == "posture" || key == "*" {
                    self.window.director.applyPosture(Settings.shared.posture(for: Settings.shared.character))
                    self.window.updateSeatGuide()
                }
            }
        }
        interactions = Interactions(window: window, agent: agent, routines: routines)
        interactions.openChat = { [weak self] prompt in self?.openBubbleChat(prompt) }
        window.onTouch = { [weak self] part in self?.interactions.touch(part) }
        window.onPet = { [weak self] in self?.interactions.pet() }
        window.onRub = { [weak self] in self?.interactions.rub() }
        chat.onSend = { [weak self] text in
            guard let self else { return }
            if self.routines.life != .awake { self.routines.setManual(.awake) }
            // If the companion is waiting for an answer, a chat message is the answer.
            if self.askContinuation != nil { self.resolveAsk(text, fromChat: true) }
            else { Task { @MainActor in await self.agent.send(text, summons: true) } }
        }

        buildStatusItem()
        routines.start()
        callHotKey = GlobalHotKey(keyCode: kVK_ANSI_C, modifiers: controlKey | optionKey) { [weak self] in self?.toggleAway() }
        if callHotKey == nil { print("⌃⌥C is taken by another app; use the menu to call or send away.") }
        let env = ProcessInfo.processInfo.environment   // test hooks
        if let tab = env["COMPANION_SETTINGS"] { openSettings(); settingsWindow?.selectTab(Int(tab) ?? 0) }
        if env["COMPANION_SCALE_DEMO"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Settings.shared.scale = 0.6 } }
        if env["COMPANION_PRINT_CONTEXT"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { print("CONTEXT:\n" + self.agentContext + "\nWINDOW: " + self.activeWindowDescription()); fflush(stdout) }
        }
        if let id = env["COMPANION_SWITCH_TO"] { DispatchQueue.main.asyncAfter(deadline: .now() + 20) { Settings.shared.character = id } }
        if let plan = env["COMPANION_AWAY_SCRIPT"] {   // e.g. "5:toggle,14:toggle,20:chat" — test hook
            for step in plan.split(separator: ",") {
                let p = step.split(separator: ":").map(String.init)
                guard p.count == 2, let t = Double(p[0]) else { continue }
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    switch p[1] {
                    case "chat": self.openChat()
                    case "history": self.openChatHistory()
                    case "say": self.say("Reminder: stretch your legs!", mood: .happy)
                    default: self.toggleAway()
                    }
                    print("AWAY \(p[1]) away=\(self.routines.away) frame=\(self.window.frame.origin) visible=\(self.window.isVisible)"); fflush(stdout)
                }
            }
        }
        if env["COMPANION_POSTURE_PREVIEW"] != nil { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.setPosturePreview(true) } }
        if let plan = env["COMPANION_SCALE_AT"] {   // e.g. "18:0.6,28:1.4" — seconds:scale
            for step in plan.split(separator: ",") {
                let p = step.split(separator: ":").compactMap { Double($0) }
                if p.count == 2 { DispatchQueue.main.asyncAfter(deadline: .now() + p[0]) { Settings.shared.scale = p[1] } }
            }
        }
        if let script = env["COMPANION_GESTURE_SCRIPT"] {   // e.g. "3:tap:face,5:tap:skirt,9:pet:head"
            for step in script.split(separator: ",") {
                let p = step.split(separator: ":", maxSplits: 2).map(String.init)
                if p.count == 3, p[1] == "chat", let t = Double(p[0]) {          // "8:chat:Hello there"
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.window.debugChatSubmit(p[2]) }
                    continue
                }
                if p.count == 2, p[1] == "ask", let t = Double(p[0]) {             // a question with four choices
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        Task { @MainActor in _ = await self.ask("I'm all ears — what do you want to do?", choices: ["Just chatting", "Play some music", "Set a reminder", "Nothing, just poking you"], placeholder: nil, mood: .happy, timeout: 20) }
                    }
                    continue
                }
                if p.count == 2, p[1] == "top", let t = Double(p[0]) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.window.move(to: .top_left, animated: false) }
                    continue
                }
                if p.count == 2, p[1] == "openchat", let t = Double(p[0]) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.openBubbleChat("Let's chat~ what's on your mind?") }
                    continue
                }
                guard p.count == 3, let t = Double(p[0]), let part = BodyPart(rawValue: p[2]) else { continue }
                DispatchQueue.main.asyncAfter(deadline: .now() + t) { self.window.characterView.replay(p[1], on: part) }
            }
        }
        if let l = env["COMPANION_LIFE"], let life = Life(rawValue: l) { routines.setManual(life) }
        if routines.life == .awake { window.say("Hi! Click the menu bar icon to chat with me.", mood: .happy) }
        if ProcessInfo.processInfo.environment["COMPANION_DEMO"] != nil { runDemo() }
        else if Settings.shared.greetOnLaunch && routines.life == .awake {
            Task { @MainActor in
                await agent.send("[The app just started. Greet the user briefly, taking the current time of day into account.]", silentOnError: true)
            }
        }
    }

    /// Smoke test: exercises speech, moods, walking and animations without the LLM.
    private func runDemo() {
        let steps: [(Double, () -> Void)] = [
            (3, { self.window.say("I feel a little sad today...", mood: .sad) }),
            (7, { _ = self.move(to: "top_left") }),
            (11, { self.window.say("Ooh! Surprise!", mood: .surprised) }),
            (14, { _ = self.move(to: "bottom_left") }),
            (18, { _ = self.play(animation: "stand_casual_stretch") }),
            (24, { _ = self.move(to: "center") }),
            (28, { self.window.say("Hehe, that tickles.", mood: .shy) }),
            (32, { _ = self.audio.play("安宁") }),
            (36, { NSApp.terminate(nil) }),
        ]
        for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
    }

    /// Loads the character chosen in Settings and swaps it in without restarting.
    private func switchCharacter() {
        guard let device else { return }
        do {
            let kit = try CharacterCatalog.make(Settings.shared.character, device: device)
            routines.perch.cancel(pauseFor: 8)
            window.setCharacter(kit)
            routines.characterName = displayName(for: kit)
            // Each character has her own conversation and memory.
            let store = ChatStore(character: Settings.shared.character)
            agent.useStore(store)
            chat.store = store
            chat.characterName = routines.characterName
            if routines.posturePreview { setPosturePreview(false) }
            routines.reapplyLife()
            settingsWindow?.refresh()
            updateAwayItem()
            let hello = "Hi! I'm \(displayName(for: kit)) now."
            callBack(greet: false) { [weak self] in self?.window.say(hello, mood: .happy) }
        } catch {
            notice("Could not load that character.\n\(error)")
        }
    }

    /// Settings → Posture "Preview": sit in place with a guide line where the window edge would be.
    private func setPosturePreview(_ on: Bool) {
        guard !on || window.director.canPerch else { return }
        routines.posturePreview = on
        if on {
            routines.perch.cancel(pauseFor: 3600)
            window.director.sit()
        } else {
            window.director.standUp()
            routines.perch.resume()
        }
        window.showSeatGuide(on)
    }

    /// Settings → Appearance → Generate Motions: idle loops, touch reactions and fidgets for a Live2D model.
    private func generateMotions() -> String {
        #if canImport(CLive2D)
        let id = Settings.shared.character
        guard id.hasPrefix("live2d:"), let r = window.characterView.renderer as? Live2DRenderer else { return "Pick a Live2D character first." }
        do {
            let result = try MotionMaker.generate(modelJSON: URL(fileURLWithPath: String(id.dropFirst(7))), parameters: r.parameters)
            switchCharacter()                                   // reload so the new motions are used
            return "Wrote \(result.written.count) motions (" + result.groups.sorted { $0.key < $1.key }.map { "\($0.key) ×\($0.value)" }.joined(separator: ", ") + ") into the model's motions_macdc folder and registered them. The original model3.json is kept as model3.json.bak."
        } catch {
            return "Couldn't generate motions: \(error.localizedDescription)"
        }
        #else
        return "This build has no Live2D support."
        #endif
    }

    private func notice(_ text: String) {
        let a = NSAlert()
        a.messageText = "Mac-DC"
        a.informativeText = text
        a.runModal()
    }

    private func fatalAlert(_ text: String) {
        let a = NSAlert()
        a.messageText = "Mac-DC"
        a.informativeText = text
        a.runModal()
        NSApp.terminate(nil)
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "✦"

        let menu = NSMenu()
        awayItem = item("Send Away", #selector(toggleAway), "c")
        awayItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(awayItem)
        menu.addItem(.separator())
        menu.addItem(item("Chat", #selector(openChat), "t"))
        menu.addItem(item("Chat History…", #selector(openChatHistory), ""))
        topItem = item("Always on Top", #selector(toggleTop), "")
        topItem.state = Settings.shared.alwaysOnTop ? .on : .off
        menu.addItem(topItem)
        perchItem = item("Sit on Windows", #selector(togglePerch), "")
        perchItem.state = Settings.shared.perch ? .on : .off
        menu.addItem(perchItem)
        menu.addItem(item("Settings…", #selector(openSettings), ","))
        menu.addItem(item("Import Model…", #selector(importModelAction), ""))
        if !CharacterCatalog.live2DAvailable { menu.addItem(item("Download Live2D…", #selector(downloadLive2D), "")) }

        let corner = NSMenuItem(title: "Move to Corner", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for a in Anchor.allCases {
            let i = item(a.rawValue.replacingOccurrences(of: "_", with: " ").capitalized, #selector(moveToCorner(_:)), "")
            i.representedObject = a.rawValue
            sub.addItem(i)
        }
        corner.submenu = sub
        menu.addItem(corner)

        let life = NSMenuItem(title: "Sleep / Rest", action: nil, keyEquivalent: "")
        let lifeMenu = NSMenu()
        for (t, sel) in [("Wake Up", #selector(wakeUp)), ("Rest on Sofa", #selector(restNow)), ("Go to Sleep", #selector(sleepNow))] {
            lifeMenu.addItem(item(t, sel, ""))
        }
        life.submenu = lifeMenu
        menu.addItem(life)

        menu.addItem(.separator())
        menu.addItem(item("Stop Music", #selector(stopMusic), ""))
        menu.addItem(item("Quit", #selector(quit), "q"))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func openChat() { callBack(greet: false) { [weak self] in self?.openBubbleChat(ReactionLines.chatInvite.randomElement()!) } }

    // MARK: Call / send away

    /// ⌃⌥C or the menu: sends her off the screen, or calls her back.
    @objc private func toggleAway() {
        if window.isAway || routines.away { callBack(greet: true) } else { sendAway() }
    }

    /// Says goodbye and walks off the nearer side of the screen (fades out if asleep, resting or on a window).
    /// While away nothing runs: no rendering, wandering, perching, window reactions or check-ins.
    private var awayGeneration = 0

    /// `goodbye`: say one of the built-in goodbye lines first (the agent says its own).
    private func sendAway(goodbye: Bool = true) {
        guard !routines.away, !window.isTravelling else { return }
        awayGeneration += 1
        if askContinuation != nil { resolveAsk(nil, fromChat: false) }
        if window.isChatting { window.endChat() }
        let perched = routines.perch.isActive
        let home = perched ? window.floorOrigin : nil        // the window she sat on may be gone when she returns
        routines.away = true
        routines.perch.cancel(pauseFor: 5)
        updateAwayItem()
        let awake = routines.life == .awake
        let go = { [weak self] in
            guard let self else { return }
            self.window.leave(walk: awake && !perched, home: home) { [weak self] in
                guard let self else { return }
                if !self.onReturn.isEmpty { self.callBack(greet: false) }
            }
        }
        if awake && goodbye {
            let line = ReactionLines.goodbye.randomElement()!
            window.say(line, mood: .happy)
            chat.append(.companion, line)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: go)
        } else {
            go()
        }
    }

    /// Brings her back where she left (walking in from that side), then runs `then`.
    /// `greet`: say hello when she arrives (not when she comes back to say something anyway).
    private func callBack(greet: Bool, then: (() -> Void)? = nil) {
        guard routines.away else { then?(); return }
        if let then { onReturn.append(then) }
        if greet { onReturn.insert({ [weak self] in
            guard let self, self.routines.life == .awake else { return }
            let line = ReactionLines.comeBack.randomElement()!
            self.window.say(line, mood: .happy)
            self.chat.append(.companion, line)
        }, at: 0) }
        guard window.isAway, !window.isTravelling else { return }   // still walking off: comes back when gone
        window.arrive(walk: routines.life == .awake) { [weak self] in
            guard let self else { return }
            self.routines.away = false
            self.routines.perch.cancel(pauseFor: 30)
            self.updateAwayItem()
            let pending = self.onReturn
            self.onReturn.removeAll()
            pending.forEach { $0() }
        }
    }

    private func updateAwayItem() {
        awayItem?.title = routines.away ? "Call \(routines.characterName)" : "Send Away"
    }
    @objc private func openChatHistory() { chat.present() }

    /// Daily chat in the speech bubble: you type in the bubble, her replies appear in it.
    private func openBubbleChat(_ prompt: String) {
        if routines.life == .sleeping { routines.setManual(.awake) }
        chat.append(.companion, prompt)
        window.openChat(prompt) { [weak self] text in
            guard let self else { return }
            self.routines.noteInteraction()
            self.chat.append(.user, text)
            Task { @MainActor in await self.agent.send(text, summons: true) }
        }
    }
    @objc private func toggleTop() { Settings.shared.alwaysOnTop.toggle(); topItem.state = Settings.shared.alwaysOnTop ? .on : .off }
    @objc private func importModelAction() { importModel() }
    @objc private func downloadLive2D() { Live2DInstaller.run() }
    @objc private func togglePerch() { Settings.shared.perch.toggle(); perchItem.state = Settings.shared.perch ? .on : .off }
    @objc private func wakeUp() { routines.setManual(.awake) }
    @objc private func restNow() { routines.setManual(.resting) }
    @objc private func sleepNow() { routines.setManual(.sleeping) }
    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindow(actions: SettingsActions(
            sleep: { [weak self] in self?.routines.setManual(.sleeping) },
            rest: { [weak self] in self?.routines.setManual(.resting) },
            wake: { [weak self] in self?.routines.setManual(.awake) },
            checkIn: { [weak self] in self?.routines.checkInNow() },
            resetPosition: { [weak self] in self?.window.move(to: .bottom_right) },
            currentWindow: { [weak self] in self?.routines.activeWindowDescription() ?? "" },
            characterName: { [weak self] in self?.routines.characterName ?? "" },
            effectivePosture: { [weak self] in self?.window.director.effectivePosture ?? Posture() },
            canPerch: { [weak self] in self?.window.director.canPerch ?? false },
            importModel: { [weak self] in self?.importModel() },
            downloadLive2D: { Live2DInstaller.run() },
            generateMotions: { [weak self] in self?.generateMotions() ?? "" },
            posturePreview: { [weak self] on in self?.setPosturePreview(on) },
            isPreviewing: { [weak self] in self?.routines.posturePreview ?? false })) }
        settingsWindow?.present()
    }
    @objc private func moveToCorner(_ s: NSMenuItem) {
        routines.perch.cancel(pauseFor: 60)
        if let raw = s.representedObject as? String, let a = Anchor(rawValue: raw) { window.move(to: a) }
    }
    @objc private func stopMusic() { audio.stop() }
    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: CompanionActions

    func say(_ text: String, mood: Mood) {
        chat.append(.companion, text)
        // Away: only answers to the user and reminders bring her back; anything else just goes into the chat history.
        // (Nor does anything she says right after leaving by herself.)
        if routines.away && (!agent.turnSummons || agent.turnActions.contains("leave")) { return }
        // Something to say while she is away (a reminder, a chat reply): she comes back to say it.
        callBack(greet: false) { [weak self] in
            guard let self else { return }
            // Talking wakes her, unless she went to sleep herself in this turn ("good night~").
            if self.routines.life == .sleeping && !self.agent.turnActions.contains("sleep") { self.routines.setManual(.awake) }
            self.window.say(text, mood: mood)
        }
    }

    func move(to position: String) -> String {
        routines.perch.cancel(pauseFor: 60)
        let p = position.trimmingCharacters(in: .whitespaces).lowercased()
        if let a = Anchor(rawValue: p) { window.move(to: a); return "moved to \(p)" }
        let nums = p.split(whereSeparator: { ", ()".contains($0) }).compactMap { Double($0) }
        if nums.count == 2 { window.move(toX: nums[0], y: nums[1]); return "moved to (\(nums[0]), \(nums[1]))" }
        return "Invalid position. Use one of \(Anchor.allCases.map(\.rawValue).joined(separator: ", ")) or \"x,y\"."
    }

    // MARK: Asking the user

    private var askContinuation: CheckedContinuation<String?, Never>?
    private var askID = 0

    func ask(_ question: String, choices: [String], placeholder: String?, mood: Mood, timeout: TimeInterval) async -> String? {
        if askContinuation != nil { resolveAsk(nil, fromChat: false) }
        if routines.away && !agent.turnSummons { return nil }
        if routines.away { await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in callBack(greet: false) { c.resume() } } }
        if routines.life == .sleeping { routines.setManual(.awake) }
        chat.append(.companion, question + (choices.isEmpty ? "" : "  [\(choices.joined(separator: " / "))]"))
        askID += 1
        let id = askID
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            askContinuation = c
            window.ask(question, choices: choices, placeholder: placeholder, mood: mood) { [weak self] answer in
                self?.resolveAsk(answer, fromChat: false)
            }
            if let t = ProcessInfo.processInfo.environment["COMPANION_AUTOANSWER"] {   // test hook
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                    if let self, self.askID == id { self.resolveAsk(t, fromChat: false) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(5, timeout)) { [weak self] in
                if let self, self.askID == id, self.askContinuation != nil { self.resolveAsk(nil, fromChat: false) }
            }
        }
    }

    /// Completes the pending question exactly once, from the bubble, the chat panel, a timeout or a replacement.
    private func resolveAsk(_ answer: String?, fromChat: Bool) {
        guard let c = askContinuation else { return }
        askContinuation = nil
        window.endAsk()
        if let answer, !fromChat { chat.append(.user, answer) }
        c.resume(returning: answer)
    }

    func hideBubble() { window.hideBubble() }

    var agentContext: String { routines.agentContext }
    var persona: String? { Persona.load(for: Settings.shared.character) }

    /// Character name: the persona's name if it has one, else the model's.
    private func displayName(for kit: CharacterKit) -> String {
        Persona.name(in: Persona.load(for: Settings.shared.character)) ?? kit.name
    }
    func activeWindowDescription() -> String { routines.activeWindowDescription() }

    func setState(_ state: String, minutes: Double?) -> String {
        let names: [String: Life] = ["awake": .awake, "wake": .awake, "stand": .awake, "resting": .resting, "rest": .resting,
                                     "sofa": .resting, "sleeping": .sleeping, "sleep": .sleeping, "bed": .sleeping]
        guard let life = names[state.lowercased().trimmingCharacters(in: .whitespaces)] else {
            return "Unknown state \"\(state)\". Use awake, resting or sleeping."
        }
        if routines.away { return "You are away (off the screen); the state can be changed when you are back." }
        let m = minutes.flatMap { $0 > 0 ? min($0, 24 * 60) : nil }
        if life == routines.life && m == nil { return "You are already \(state)." }
        routines.setManual(life, for: m, quiet: true)
        let lilith = Settings.shared.character == CharacterCatalog.lilith
        let place = life == .resting ? (lilith ? " on your sofa" : "") : life == .sleeping ? (lilith ? " in bed" : "") : ""
        let until = m.map { " for \(Int($0.rounded())) minutes, then your schedule applies again" } ?? " until your daily schedule changes (or the user wakes you)"
        return "Now \(life == .awake ? "awake" : life == .resting ? "resting" : "sleeping")\(place)\(until)."
    }

    func leave(returnAfter minutes: Double?) -> String {
        if routines.away { return "You are already away." }
        sendAway(goodbye: false)
        guard let m = minutes, m > 0 else { return "You walked off the screen. The user can call you back." }
        let gen = awayGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + min(m, 24 * 60) * 60) { [weak self] in
            guard let self, self.routines.away, self.awayGeneration == gen else { return }
            self.callBack(greet: true)
        }
        return "You walked off the screen and will come back in \(Int(m.rounded())) minutes (or sooner if the user calls you)."
    }

    func agentBusy(_ busy: Bool) {
        let d = window.director
        if busy { d.setMood(.thinking) } else if d.mood == .thinking { d.setMood(.idle) }
    }

    var animationNames: [String] { window.director.animationNames }

    func play(animation: String) -> String {
        window.director.play(animation) ? "playing \(animation)" : "No such animation: \(animation). Use list_animations."
    }

    /// Always asks the user first, showing the exact command.
    func confirmAndRun(_ command: String) async -> String {
        guard !command.isEmpty else { return "empty command" }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Allow the companion to run this command?"
        alert.informativeText = command
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Run")
        guard alert.runModal() == .alertSecondButtonReturn else { return "User denied the command." }

        return await Task.detached { () -> String in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-c", command]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            do { try p.run() } catch { return "Failed to start: \(error.localizedDescription)" }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            var out = String(decoding: data, as: UTF8.self)
            if out.count > 4000 { out = String(out.prefix(4000)) + "\n…[truncated]" }
            return "exit \(p.terminationStatus)\n\(out)"
        }.value
    }
}
