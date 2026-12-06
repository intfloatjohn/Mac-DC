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
        super.init(contentRect: NSRect(x: 0, y: 0, width: 560, height: 500),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        title = "Companion Settings"
        isReleasedWhenClosed = false
        build()
    }

    func present() {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func selectTab(_ i: Int) { (contentView as? NSTabView)?.selectTabViewItem(at: min(max(i, 0), 5)) }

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
        let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 560, height: 500))
        tabs.autoresizingMask = [.width, .height]
        for (name, page) in [("Appearance", appearance()), ("Posture", posturePage()), ("Agent", agent()), ("Behavior", behavior()),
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
        bind(popup) { c in
            if let id = (c as! NSPopUpButton).selectedItem?.representedObject as? String, id != Settings.shared.character {
                Settings.shared.character = id
            }
        }
        var views: [NSView] = [popup, button("Import Model…") { [weak self] in self?.actions.importModel() }]
        if !CharacterCatalog.live2DAvailable { views.append(button("Download Live2D…") { [weak self] in self?.actions.downloadLive2D() }) }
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

    private func agent() -> NSView {
        let cfg = AgentConfig.load()
        let host = URL(string: cfg.baseURL)?.host ?? cfg.baseURL
        return page([
            [label("Check in every"), slider(0, 120, s.loopMinutes, step: 5,
                format: { $0 == 0 ? "Off" : "\(Int($0)) min" }) { Settings.shared.loopMinutes = $0 }],
            [label("Max steps per turn"), stepper(s.maxSteps, 1, 30, suffix: "steps") { Settings.shared.maxSteps = $0 }],
            [label(""), check("Greet me when the app starts", s.greetOnLaunch) { Settings.shared.greetOnLaunch = $0 }],
            [label(""), button("Check in now") { self.actions.checkIn() }],
            [label("Model"), NSTextField(labelWithString: "\(cfg.model)  @  \(host)")],
        ], note: "The agent loop wakes the companion on this interval so she can decide whether to say or do something (she stays quiet if there's nothing natural to say). It pauses while she's resting or asleep. Model and endpoint are set in config.json.")
    }

    private func behavior() -> NSView {
        page([
            [label("Idle fidgets"), check("Stretch, look around, yawn…", s.fidgets) { Settings.shared.fidgets = $0 }],
            [label("Fidget about every"), slider(10, 120, s.fidgetSeconds, step: 5, format: { "\(Int($0)) s" }) { Settings.shared.fidgetSeconds = $0 }],
            [label("Clicks"), check("React when I click her", s.clickReactions) { Settings.shared.clickReactions = $0 }],
            [label("Windows"), check("Sit on top of my windows", s.perch) { Settings.shared.perch = $0 }],
            [label("Wandering"), check("Walk to a random spot now and then", s.wander) { Settings.shared.wander = $0 }],
            [label("Wander every"), slider(1, 60, s.wanderMinutes, step: 1, format: { "\(Int($0)) min" }) { Settings.shared.wanderMinutes = $0 }],
        ], note: "Lilith only (Live2D characters stay on the desktop). She sits on the top edge of the frontmost window, rides along when you move it, hops to the next window when you switch, and falls if it closes. Dragging her or using Move to Corner makes her stay off windows for a couple of minutes. Fidgets, wandering and perching only happen while she's awake.")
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
