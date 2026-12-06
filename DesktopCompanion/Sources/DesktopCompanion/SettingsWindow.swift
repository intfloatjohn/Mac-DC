import AppKit

struct SettingsActions {
    var sleep: () -> Void
    var rest: () -> Void
    var wake: () -> Void
    var checkIn: () -> Void
    var resetPosition: () -> Void
    var currentWindow: () -> String
    var characterName: () -> String
    var effectivePosture: () -> Posture
    var canPerch: () -> Bool
    var importModel: () -> Void
    var downloadLive2D: () -> Void
    /// Writes motions for the current Live2D character and reloads it; returns a status line.
    var generateMotions: () -> String
    var posturePreview: (Bool) -> Void
    var isPreviewing: () -> Bool
}

/// Target object that forwards a control's action to a closure (kept alive by the window).
private final class Binder: NSObject {
    let handler: (NSControl) -> Void
    init(_ h: @escaping (NSControl) -> Void) { handler = h }
    @objc func fire(_ sender: NSControl) { handler(sender) }
}

final class SettingsWindow: NSWindow, NSTextFieldDelegate {
    private let actions: SettingsActions
    private var binders: [Binder] = []
    private var currentLabel: NSTextField?
    private var ignoredField: NSTextField?
    private var s: Settings { .shared }

    init(actions: SettingsActions) {
        self.actions = actions
        super.init(contentRect: NSRect(x: 0, y: 0, width: 660, height: 540),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        title = "Mac-DC Settings"
        isReleasedWhenClosed = false
        build()
    }

    func present() {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectTab(_ i: Int) { (contentView as? NSTabView)?.selectTabViewItem(at: min(max(i, 0), 7)) }

    /// Rebuilds the pages (e.g. after the character changed), keeping the selected tab.
    func refresh() {
        let tabs = contentView as? NSTabView
        let selected = tabs?.selectedTabViewItem.map { tabs!.indexOfTabViewItem($0) } ?? 0
        build()
        selectTab(selected)
    }

    // MARK: Layout

    private func build() {
        binders.removeAll()
        let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 660, height: 540))
        tabs.autoresizingMask = [.width, .height]
        for (name, page) in [("Appearance", appearance()), ("Persona", personaPage()), ("Posture", posturePage()), ("AI Model", modelPage()), ("Agent", agent()), ("Behavior", behavior()),
                             ("Schedule", schedule()), ("Awareness", awareness())] {
            let item = NSTabViewItem(identifier: name)
            item.label = name
            item.view = page
            tabs.addTabViewItem(item)
        }
        contentView = tabs
    }

    private func page(_ rows: [[NSView]], note: String? = nil) -> NSView {
        let grid = NSGridView(views: rows)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.columnSpacing = 12
        grid.rowSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .leading
        for i in 0..<grid.numberOfRows where grid.row(at: i).numberOfCells == 2 && rows[i].count == 1 {
            grid.row(at: i).mergeCells(in: NSRange(location: 0, length: 2))
        }
        let container = NSView()
        container.addSubview(grid)
        var constraints = [
            grid.topAnchor.constraint(equalTo: container.topAnchor, constant: 22),
            grid.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
        ]
        if let note {
            let l = NSTextField(wrappingLabelWithString: note)
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.preferredMaxLayoutWidth = 480
            l.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(l)
            constraints += [l.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
                            l.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
                            l.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14)]
        }
        NSLayoutConstraint.activate(constraints)
        return container
    }

    // MARK: Controls

    private func label(_ t: String) -> NSTextField {
        let l = NSTextField(labelWithString: t)
        l.alignment = .right
        return l
    }

    private func bind(_ c: NSControl, _ h: @escaping (NSControl) -> Void) {
        let b = Binder(h)
        binders.append(b)
        c.target = b
        c.action = #selector(Binder.fire(_:))
    }

    private func check(_ title: String, _ get: Bool, _ set: @escaping (Bool) -> Void) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        b.state = get ? .on : .off
        bind(b) { set(($0 as! NSButton).state == .on) }
        return b
    }

    private func button(_ title: String, _ h: @escaping () -> Void) -> NSButton {
        let b = NSButton(title: title, target: nil, action: nil)
        b.bezelStyle = .rounded
        bind(b) { _ in h() }
        return b
    }

    /// A slider with a live value label to its right.
    private func slider(_ lo: Double, _ hi: Double, _ value: Double, step: Double = 0,
                        format: @escaping (Double) -> String, _ set: @escaping (Double) -> Void) -> NSView {
        let sl = NSSlider(value: value, minValue: lo, maxValue: hi, target: nil, action: nil)
        sl.widthAnchor.constraint(equalToConstant: 220).isActive = true
        let val = NSTextField(labelWithString: format(value))
        val.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
        bind(sl) { c in
            var v = (c as! NSSlider).doubleValue
            if step > 0 { v = (v / step).rounded() * step }
            val.stringValue = format(v)
            set(v)
        }
        let st = NSStackView(views: [sl, val])
        st.spacing = 8
        return st
    }

    private func timePicker(_ minutes: Int, _ set: @escaping (Int) -> Void) -> NSDatePicker {
        let p = NSDatePicker()
        p.datePickerStyle = .textFieldAndStepper
        p.datePickerElements = .hourMinute
        p.dateValue = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        bind(p) { set(Schedule.minutesNow(($0 as! NSDatePicker).dateValue)) }
        return p
    }

    private func range(_ from: Int, _ to: Int, _ setFrom: @escaping (Int) -> Void, _ setTo: @escaping (Int) -> Void) -> NSView {
        let st = NSStackView(views: [timePicker(from, setFrom), NSTextField(labelWithString: "to"), timePicker(to, setTo)])
        st.spacing = 8
        return st
    }

    private func stepper(_ value: Int, _ lo: Int, _ hi: Int, suffix: String, _ set: @escaping (Int) -> Void) -> NSView {
        let st = NSStepper()
        st.minValue = Double(lo); st.maxValue = Double(hi); st.integerValue = value
        let l = NSTextField(labelWithString: "\(value) \(suffix)")
        l.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        bind(st) { c in
            let v = (c as! NSStepper).integerValue
            l.stringValue = "\(v) \(suffix)"
            set(v)
        }
        let row = NSStackView(views: [st, l])
        row.spacing = 8
        return row
    }

    // MARK: Pages

    private func characterPicker() -> NSView {
        let popup = NSPopUpButton()
        let entries = CharacterCatalog.available()
        for e in entries { popup.addItem(withTitle: e.name); popup.lastItem?.representedObject = e.id }
        if let i = entries.firstIndex(where: { $0.id == Settings.shared.character }) { popup.selectItem(at: i) }
        let remove = button("Remove…") { [weak self] in
            guard let self, let id = popup.selectedItem?.representedObject as? String else { return }
            self.confirmRemove(id: id, name: popup.titleOfSelectedItem ?? "this character")
        }
        remove.isEnabled = CharacterCatalog.modelFolder(for: Settings.shared.character) != nil
        bind(popup) { [weak remove] c in
            let id = (c as! NSPopUpButton).selectedItem?.representedObject as? String ?? ""
            remove?.isEnabled = CharacterCatalog.modelFolder(for: id) != nil
            if !id.isEmpty, id != Settings.shared.character { Settings.shared.character = id }
        }
        var views: [NSView] = [popup, button("Import Model…") { [weak self] in self?.actions.importModel() }, remove]
        if !CharacterCatalog.live2DAvailable { views.append(button("Download Live2D…") { [weak self] in self?.actions.downloadLive2D() }) }
        if Settings.shared.character.hasPrefix("live2d:") {
            views.append(button("Generate Motions") { [weak self] in
                guard let self else { return }
                let a = NSAlert()
                a.messageText = "Motions"
                a.informativeText = self.actions.generateMotions()
                a.beginSheetModal(for: self)
            })
        }
        let st = NSStackView(views: views)
        st.spacing = 8
        return st
    }

    private func appearance() -> NSView {
        page([
            [label("Character"), characterPicker()],
            [label("Size"), slider(40, 160, s.scale * 100, step: 5, format: { "\(Int($0))%" }) { Settings.shared.scale = $0 / 100 }],
            [label("Speech bubble stays"), slider(0.4, 4, s.bubbleLinger, step: 0.1, format: { String(format: "×%.1f", $0) }) { Settings.shared.bubbleLinger = $0 }],
            [label(""), check("Keep above other windows", s.alwaysOnTop) { Settings.shared.alwaysOnTop = $0 }],
            [label(""), button("Move to bottom-right corner") { self.actions.resetPosition() }],
            [label(""), button("Reset all settings…") { self.confirmReset() }],
        ], note: "Import Model copies a Spine 4.2 skeleton (.skel/.json with its .atlas and images) or a Live2D model folder (.model3.json) into Assets and selects it."
            + (CharacterCatalog.live2DAvailable ? "" : " Live2D needs the Cubism SDK: Download Live2D fetches it from live2d.com (with sample models) and rebuilds the app.")
            + " Size changes apply live; drag the character anywhere, or click it for a reaction.")
    }

    // MARK: Persona (who the AI is roleplaying)

    private func personaPage() -> NSView {
        let id = Settings.shared.character
        let saved = Persona.load(for: id)
        let fileURL = Persona.fileURL(for: id)
        let container = NSView()

        let title = NSTextField(labelWithString: "Who the AI plays: \(actions.characterName())")
        title.font = .boldSystemFont(ofSize: 13)
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.string = saved ?? (fileURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? Persona.template(name: actions.characterName()))
        scroll.borderType = .bezelBorder

        let status = NSTextField(labelWithString: saved == nil ? "No persona yet: this is a template. Fill it in and Save." : "")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let save = button("Save") {
            do {
                try Persona.save(text.string, for: id)
                status.stringValue = "Saved. The AI uses it from the next message."
                status.textColor = .systemGreen
            } catch {
                status.stringValue = "Couldn't save: \(error)"
                status.textColor = .systemRed
            }
        }
        let revert = button("Revert") { text.string = Persona.load(for: id) ?? Persona.template(name: self.actions.characterName()) }
        let open = button("Open in Editor") {
            guard let url = fileURL else { return }
            if !FileManager.default.fileExists(atPath: url.path) { try? Persona.save(text.string, for: id) }
            NSWorkspace.shared.open(url)
        }
        open.isEnabled = fileURL != nil
        save.isEnabled = fileURL != nil
        let buttons = NSStackView(views: [save, revert, open, status])
        buttons.spacing = 8
        let note = NSTextField(wrappingLabelWithString: "This character card goes into every AI request, so the AI knows who it is roleplaying: personality, way of speaking, background, how she treats you. The first \"# Heading\" is used as her name. Saved as \(fileURL?.path ?? "—").")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .secondaryLabelColor

        for v in [title, scroll, buttons, note] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(v) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            note.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 10),
            note.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            note.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            note.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -14),
        ])
        return container
    }

    private func posturePage() -> NSView {
        let id = Settings.shared.character
        guard actions.canPerch() else {
            return page([[label("Character"), NSTextField(labelWithString: actions.characterName())]],
                        note: "Live2D characters don't sit on windows (they have no sitting pose), so there is nothing to adjust here. Switch to Lilith to use sitting on windows.")
        }
        let p = actions.effectivePosture()
        let previewButton = NSButton(checkboxWithTitle: "Preview: sit here and show the window edge", target: nil, action: nil)
        previewButton.state = actions.isPreviewing() ? .on : .off
        bind(previewButton) { [weak self] c in self?.actions.posturePreview((c as! NSButton).state == .on) }
        return page([
            [label("Character"), NSTextField(labelWithString: actions.characterName())],
            [label(""), previewButton],
            [label("Seat height"), slider(-400, 400, -p.seatOffset, step: 10, format: { $0 == 0 ? "default" : ($0 > 0 ? "+\(Int($0))" : "\(Int($0))") }) { v in
                var cur = Settings.shared.posture(for: id); cur.seatOffset = -v; Settings.shared.setPosture(cur, for: id)
            }],
            [label(""), button("Reset") { [weak self] in Settings.shared.resetPosture(for: id); self?.refresh() }],
        ], note: "Moves Lilith up or down where she sits on a window's top edge. Use Preview to see it live.")
    }

    // MARK: AI model connection

    private struct Provider { let name: String; let url: String; let model: String; let needsKey: Bool }
    private static let providers = [
        Provider(name: "DeepSeek", url: "https://api.deepseek.com/chat/completions", model: "deepseek-chat", needsKey: true),
        Provider(name: "OpenAI", url: "https://api.openai.com/v1/chat/completions", model: "", needsKey: true),
        Provider(name: "OpenRouter", url: "https://openrouter.ai/api/v1/chat/completions", model: "", needsKey: true),
        Provider(name: "Ollama (local)", url: "http://localhost:11434/v1/chat/completions", model: "llama3.1", needsKey: false),
    ]

    private func modelPage() -> NSView {
        let cfg = AgentConfig.load()
        let urlField = NSTextField(string: cfg.baseURL)
        urlField.widthAnchor.constraint(equalToConstant: 340).isActive = true
        urlField.placeholderString = "https://…/chat/completions"
        let modelBox = NSComboBox()
        modelBox.stringValue = cfg.model
        modelBox.completes = true
        modelBox.numberOfVisibleItems = 12
        modelBox.widthAnchor.constraint(equalToConstant: 230).isActive = true
        let keySecure = NSSecureTextField(string: cfg.apiKey)
        let keyPlain = NSTextField(string: cfg.apiKey)
        for f in [keySecure, keyPlain] { f.widthAnchor.constraint(equalToConstant: 340).isActive = true; f.placeholderString = "API key (leave empty for local servers)" }
        keyPlain.isHidden = true
        var key: String { keyPlain.isHidden ? keySecure.stringValue : keyPlain.stringValue }

        let status = NSTextField(wrappingLabelWithString: "")
        status.preferredMaxLayoutWidth = 340
        status.font = .systemFont(ofSize: 11)
        func setStatus(_ text: String, ok: Bool?) {
            status.stringValue = text
            status.textColor = ok == nil ? .secondaryLabelColor : (ok! ? .systemGreen : .systemRed)
        }

        // Provider presets fill in the URL (and a default model).
        let provider = NSPopUpButton()
        provider.addItem(withTitle: "Custom")
        for p in Self.providers { provider.addItem(withTitle: p.name) }
        if let i = Self.providers.firstIndex(where: { $0.url == cfg.baseURL }) { provider.selectItem(at: i + 1) }
        bind(provider) { c in
            let i = (c as! NSPopUpButton).indexOfSelectedItem - 1
            guard i >= 0 else { return }
            let p = Self.providers[i]
            urlField.stringValue = p.url
            modelBox.stringValue = p.model
            modelBox.removeAllItems()
            setStatus(p.needsKey ? "Enter your \(p.name) API key, then Save." : "No key needed for a local server. Save when ready.", ok: nil)
        }

        let showKey = NSButton(checkboxWithTitle: "Show", target: nil, action: nil)
        bind(showKey) { c in
            let show = (c as! NSButton).state == .on
            if show { keyPlain.stringValue = keySecure.stringValue } else { keySecure.stringValue = keyPlain.stringValue }
            keyPlain.isHidden = !show; keySecure.isHidden = show
        }
        let keyRow = NSStackView(views: [keySecure, keyPlain, showKey])
        keyRow.spacing = 8

        let fetch = button("Fetch models") {
            setStatus("Asking the server for its models…", ok: nil)
            let url = urlField.stringValue, k = key
            Task { @MainActor in
                do {
                    let models = try await AgentConfig.fetchModels(baseURL: url, apiKey: k)
                    modelBox.removeAllItems()
                    modelBox.addItems(withObjectValues: models)
                    setStatus(models.isEmpty ? "The server listed no models; type the name instead." : "\(models.count) models found; pick one from the list.", ok: !models.isEmpty)
                } catch {
                    setStatus("Couldn't list models (\(error.localizedDescription)). You can still type the model name.", ok: false)
                }
            }
        }
        let modelRow = NSStackView(views: [modelBox, fetch])
        modelRow.spacing = 8

        let save = button("Save") {
            let url = urlField.stringValue.trimmingCharacters(in: .whitespaces)
            let model = modelBox.stringValue.trimmingCharacters(in: .whitespaces)
            guard URL(string: url)?.scheme?.hasPrefix("http") == true else { setStatus("The base URL must start with http:// or https://", ok: false); return }
            guard !model.isEmpty else { setStatus("Enter a model name (or use Fetch models).", ok: false); return }
            do {
                try AgentConfig.save(baseURL: url, model: model, apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
                setStatus("Saved. The companion uses it from the next message.", ok: true)
            } catch {
                setStatus("Couldn't save: \(error.localizedDescription)", ok: false)
            }
        }
        let test = button("Test connection") {
            setStatus("Testing…", ok: nil)
            let url = urlField.stringValue, model = modelBox.stringValue, k = key
            Task { @MainActor in
                if let err = await AgentConfig.test(baseURL: url, model: model, apiKey: k) { setStatus("Failed: \(err)", ok: false) }
                else { setStatus("Connected: \(model) answered.", ok: true) }
            }
        }
        let buttons = NSStackView(views: [save, test])
        buttons.spacing = 8

        var note = "Any OpenAI-compatible Chat Completions endpoint with tool calling works. Settings are saved to \(AgentConfig.fileURL.path) (readable only by you); the key is never sent anywhere except that endpoint."
        let overrides = AgentConfig.environmentOverrides
        if !overrides.isEmpty { note += " Note: environment variables \(overrides.joined(separator: ", ")) are set and override these values while the app runs." }
        return page([
            [label("Provider"), provider],
            [label("Base URL"), urlField],
            [label("Model"), modelRow],
            [label("API key"), keyRow],
            [label(""), buttons],
            [label(""), status],
        ], note: note)
    }

    private func agent() -> NSView {
        let cfg = AgentConfig.load()
        let host = URL(string: cfg.baseURL)?.host ?? cfg.baseURL
        return page([
            [label("Check in every"), slider(0, 120, s.loopMinutes, step: 5,
                format: { $0 == 0 ? "Off" : "\(Int($0)) min" }) { Settings.shared.loopMinutes = $0 }],
            [label("Max steps per turn"), stepper(s.maxSteps, 1, 30, suffix: "steps") { Settings.shared.maxSteps = $0 }],
            [label("Auto-compact after"), slider(0, 120, Double(s.compactAfter), step: 10,
                format: { $0 == 0 ? "Off" : "\(Int($0)) messages" }) { Settings.shared.compactAfter = Int($0) }],
            [label(""), check("Greet me when the app starts", s.greetOnLaunch) { Settings.shared.greetOnLaunch = $0 }],
            [label(""), button("Check in now") { self.actions.checkIn() }],
            [label("Model"), NSTextField(labelWithString: "\(cfg.model)  @  \(host)  (change in AI Model)")],
        ], note: "The agent loop wakes the companion on this interval so she can decide whether to say or do something (she stays quiet if there's nothing natural to say). It pauses while she's resting or asleep. Auto-compact: once the conversation gets this long, the older part is summarised into her memory (kept per character; see Chat History, where you can also compact or clear it). Off = the oldest messages are simply dropped.")
    }

    private func behavior() -> NSView {
        page([
            [label("Idle fidgets"), check("Stretch, look around, yawn…", s.fidgets) { Settings.shared.fidgets = $0 }],
            [label("Fidget about every"), slider(10, 120, s.fidgetSeconds, step: 5, format: { "\(Int($0)) s" }) { Settings.shared.fidgetSeconds = $0 }],
            [label("Clicks"), check("React when I click her", s.clickReactions) { Settings.shared.clickReactions = $0 }],
            [label("Windows"), check("Sit on top of my windows", s.perch) { Settings.shared.perch = $0 }],
            [label("Air thickness"), slider(0, 100, s.airThickness * 100, step: 5, format: { v in
                v <= 15 ? "thin (\(Int(v))%)" : v >= 85 ? "thick (\(Int(v))%)" : "\(Int(v))%" }) { Settings.shared.airThickness = $0 / 100 }],
            [label("Hair & dress reaction"), slider(0, 100, s.swing * 100, step: 5, format: { v in
                v == 0 ? "off" : v <= 30 ? "gentle (\(Int(v))%)" : v >= 75 ? "lively (\(Int(v))%)" : "\(Int(v))%" }) { Settings.shared.swing = $0 / 100 }],
            [label("Wandering"), check("Walk to a random spot now and then", s.wander) { Settings.shared.wander = $0 }],
            [label("Wander every"), slider(1, 60, s.wanderMinutes, step: 1, format: { "\(Int($0)) min" }) { Settings.shared.wanderMinutes = $0 }],
        ], note: "Air thickness: how she moves through the air when you drag or drop her: thin air = fast falls and bouncy hair and dress, thick air = slow, floaty falls and hair that settles quickly. Sitting on windows: Lilith only (Live2D characters stay on the desktop). She sits on the top edge of the frontmost window, rides along when you move it, hops to the next window when you switch, and falls if it closes. Dragging her or using Move to Corner makes her stay off windows for a couple of minutes. Fidgets, wandering and perching only happen while she's awake.")
    }

    private func schedule() -> NSView {
        page([
            [label("Sleep"), check("Sleep in bed during these hours", s.sleepEnabled) { Settings.shared.sleepEnabled = $0 }],
            [label(""), range(s.sleepStart, s.sleepEnd, { Settings.shared.sleepStart = $0 }, { Settings.shared.sleepEnd = $0 })],
            [label("Rest"), check("Rest on the sofa during these hours", s.restEnabled) { Settings.shared.restEnabled = $0 }],
            [label(""), range(s.restStart, s.restEnd, { Settings.shared.restStart = $0 }, { Settings.shared.restEnd = $0 })],
            [label("Daylight"), check("Tint her to match the time of day", s.daylightEnabled) { Settings.shared.daylightEnabled = $0 }],
            [label("Sunrise / sunset"), range(s.sunrise, s.sunset, { Settings.shared.sunrise = $0 }, { Settings.shared.sunset = $0 })],
            [label("Tint strength"), slider(0, 100, s.daylightStrength * 100, step: 5, format: { "\(Int($0))%" }) { Settings.shared.daylightStrength = $0 / 100 }],
            [label("Right now"), {
                let st = NSStackView(views: [self.button("Wake up") { self.actions.wake() },
                                             self.button("Rest") { self.actions.rest() },
                                             self.button("Sleep") { self.actions.sleep() }])
                st.spacing = 8
                return st
            }()],
        ], note: "Ranges may cross midnight (e.g. 23:00 to 07:00). Sleep wins if sleep and rest overlap. A manual change lasts until the schedule next changes. Chatting with her or clicking her wakes her.")
    }

    private func awareness() -> NSView {
        let current = NSTextField(labelWithString: "—")
        current.lineBreakMode = .byTruncatingTail
        current.widthAnchor.constraint(lessThanOrEqualToConstant: 340).isActive = true
        currentLabel = current
        let ignored = NSTextField(string: s.ignoredApps)
        ignored.placeholderString = "App names, comma separated"
        ignored.widthAnchor.constraint(equalToConstant: 300).isActive = true
        ignored.delegate = self
        ignoredField = ignored
        let status = NSTextField(labelWithString: "")
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let updateStatus = { status.stringValue = ActiveWindow.hasAccessibility ? "Accessibility: granted" : "Accessibility: not granted (Screen Recording also works)" }
        updateStatus()
        let refresh = { current.stringValue = Settings.shared.windowAwareness ? self.actions.currentWindow() : "(detection is off)" }
        refresh()

        return page([
            [label("Active app"), check("Let her see which app I'm using", s.windowAwareness) { Settings.shared.windowAwareness = $0; refresh() }],
            [label("Window title"), check("Also read the window title", s.includeTitle) { Settings.shared.includeTitle = $0; refresh() }],
            [label(""), { let st = NSStackView(views: [self.button("Grant Accessibility…") { ActiveWindow.requestAccessibility(); updateStatus() }, status]); st.spacing = 10; return st }()],
            [label("Reactions"), check("Comment when I switch apps", s.reactToWindow) { Settings.shared.reactToWindow = $0 }],
            [label("At most once every"), slider(1, 60, s.reactCooldownMinutes, step: 1, format: { "\(Int($0)) min" }) { Settings.shared.reactCooldownMinutes = $0 }],
            [label("Never look at"), ignored],
            [label("Currently"), { let st = NSStackView(views: [current, self.button("Refresh") { refresh() }]); st.spacing = 10; return st }()],
        ], note: "Privacy: when this is on, the app name (and the window title, if enabled) is sent to the AI model as context. Window titles can contain private information, so that option is off by default and needs Screen Recording or Accessibility permission. Apps on the ignore list are never reported.")
    }

    // MARK: Actions

    func controlTextDidEndEditing(_ obj: Notification) {
        if let f = obj.object as? NSTextField, f === ignoredField { Settings.shared.ignoredApps = f.stringValue }
    }

    private func confirmRemove(id: String, name: String) {
        let a = NSAlert()
        a.messageText = "Move \(name) to the Trash?"
        a.informativeText = "The model's folder is moved to the Trash (you can put it back from there). Lilith can't be removed here."
        a.addButton(withTitle: "Move to Trash")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: self) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            do {
                if Settings.shared.character == id {           // switch away first
                    let next = CharacterCatalog.available().first { $0.id != id }?.id ?? CharacterCatalog.lilith
                    Settings.shared.character = next
                }
                try CharacterCatalog.removeModel(id)
                self?.refresh()
            } catch {
                let e = NSAlert(); e.messageText = "Couldn't remove it"; e.informativeText = "\(error)"; e.runModal()
            }
        }
    }

    private func confirmReset() {
        let a = NSAlert()
        a.messageText = "Reset all settings to their defaults?"
        a.addButton(withTitle: "Reset")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: self) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            Settings.shared.resetAll()
            self?.build()
        }
    }
}
