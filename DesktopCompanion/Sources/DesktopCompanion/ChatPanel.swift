import AppKit

/// Chat History: the saved conversation with the current character (with times and day headers), her memory
/// summary at the top, an input line, and buttons to compact the conversation or clear it.
final class ChatPanel: NSPanel, NSTextFieldDelegate {
    var onSend: ((String) -> Void)?
    /// Summarise the conversation now; the completion gets a status line.
    var onCompact: ((@escaping (String) -> Void) -> Void)?
    /// `everything`: also forget the memory and the agent's context; otherwise only the log is cleared.
    var onClear: ((_ everything: Bool) -> Void)?

    var store: ChatStore { didSet { reload() } }
    var characterName = "Companion" { didSet { title = "Chat with \(characterName)"; reload() } }

    private let input = NSTextField()
    private let history = NSTextView()
    private let status = NSTextField(labelWithString: "")
    private let compactButton = NSButton(title: "Compact Now", target: nil, action: nil)
    private let clearButton = NSButton(title: "Clear…", target: nil, action: nil)

    override var canBecomeKey: Bool { true }

    init(store: ChatStore) {
        self.store = store
        super.init(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Chat History"
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 340, height: 260)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = history
        history.isEditable = false
        history.font = .systemFont(ofSize: 13)
        history.autoresizingMask = [.width]
        history.textContainerInset = NSSize(width: 6, height: 6)

        input.placeholderString = "Say something…"
        input.delegate = self
        input.target = self
        input.action = #selector(send)

        compactButton.target = self; compactButton.action = #selector(compact)
        clearButton.target = self; clearButton.action = #selector(clear)
        for b in [compactButton, clearButton] { b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11) }
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [status, NSView(), compactButton, clearButton])
        bar.orientation = .horizontal
        bar.spacing = 6

        let stack = NSStackView(views: [bar, scroll, input])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16),
            bar.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            input.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        contentView = content
        reload()
    }

    func present() {
        reload()
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        makeFirstResponder(input)
    }

    /// Adds a line to the log (saved) and to the view.
    func append(_ speaker: ChatEntry.Speaker, _ text: String) {
        let lastDay = store.log.last.map { Calendar.current.startOfDay(for: $0.time) }
        store.append(speaker, text)
        guard let entry = store.log.last else { return }
        if lastDay != Calendar.current.startOfDay(for: entry.time) { history.textStorage?.append(dayHeader(entry.time)) }
        history.textStorage?.append(line(entry))
        history.scrollToEndOfDocument(nil)
        updateStatus()
    }

    /// Redraws everything from the store.
    func reload() {
        let text = NSMutableAttributedString()
        if !store.summary.isEmpty {
            text.append(NSAttributedString(string: "What \(characterName) remembers\n", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor]))
            text.append(NSAttributedString(string: store.summary + "\n\n", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        var day: Date?
        for e in store.log {
            let d = Calendar.current.startOfDay(for: e.time)
            if d != day { text.append(dayHeader(e.time)); day = d }
            text.append(line(e))
        }
        if store.log.isEmpty && store.summary.isEmpty {
            text.append(NSAttributedString(string: "No messages yet.\n", attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        history.textStorage?.setAttributedString(text)
        history.scrollToEndOfDocument(nil)
        updateStatus()
    }

    func showStatus(_ text: String) { status.stringValue = text }

    private func updateStatus() {
        let words = store.summary.split { $0 == " " || $0 == "\n" }.count
        status.stringValue = "\(store.log.count) messages · context \(store.context.count)"
            + (words > 0 ? " · memory \(words) words" : "")
    }

    private static let timeFormat: DateFormatter = { let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none; return f }()
    private static let dayFormat: DateFormatter = { let f = DateFormatter(); f.dateStyle = .full; f.timeStyle = .none; f.doesRelativeDateFormatting = true; return f }()

    private func dayHeader(_ date: Date) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.paragraphSpacingBefore = 6
        return NSAttributedString(string: Self.dayFormat.string(from: date) + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.tertiaryLabelColor, .paragraphStyle: p])
    }

    private func line(_ e: ChatEntry) -> NSAttributedString {
        let s = NSMutableAttributedString(string: Self.timeFormat.string(from: e.time) + "  ", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor])
        let user = e.speaker == .user
        s.append(NSAttributedString(string: (user ? "You" : characterName) + ": ", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: user ? NSColor.controlAccentColor : NSColor.labelColor]))
        s.append(NSAttributedString(string: e.text + "\n", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]))
        return s
    }

    @objc private func send() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        append(.user, text)
        onSend?(text)
    }

    @objc private func compact() {
        compactButton.isEnabled = false
        status.stringValue = "Summarising…"
        onCompact? { [weak self] result in
            self?.compactButton.isEnabled = true
            self?.reload()
            self?.status.stringValue = result
        }
    }

    @objc private func clear() {
        let a = NSAlert()
        a.messageText = "Clear the chat with \(characterName)?"
        a.informativeText = "Clear Log removes the messages shown here; \(characterName) still remembers the conversation.\nForget Everything also erases what she remembers (her memory and the conversation context)."
        a.addButton(withTitle: "Clear Log")
        a.addButton(withTitle: "Forget Everything")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: self) { [weak self] r in
            switch r {
            case .alertFirstButtonReturn: self?.onClear?(false)
            case .alertSecondButtonReturn: self?.onClear?(true)
            default: return
            }
            self?.reload()
        }
    }
}
