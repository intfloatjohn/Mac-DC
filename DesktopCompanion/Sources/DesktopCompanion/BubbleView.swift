import AppKit

/// Native speech bubble pinned to the top of the companion window.
/// Shows plain speech, or — in "ask" mode — a question with an input box and optional choice buttons.
final class BubbleView: NSView, NSTextFieldDelegate {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let field = NSTextField()
    var inputField: NSTextField { field }
    private let sendButton = NSButton(title: "Send", target: nil, action: nil)
    private let closeButton = NSButton(title: "✕", target: nil, action: nil)
    private var choiceButtons: [NSButton] = []
    private var hideTimer: Timer?
    private let tail: CGFloat = 10
    private let pad: CGFloat = 12
    static let maxTextWidth: CGFloat = 280

    /// Where the tail points: down at her head (bubble above her), or sideways (bubble beside her).
    enum TailEdge { case bottom, left, right }
    var tailEdge = TailEdge.bottom { didSet { if tailEdge != oldValue { needsDisplay = true } } }
    /// Tail position along the edge (points from the left for .bottom, from the bottom for .left/.right); nil = centred.
    var tailPosition: CGFloat? { didSet { needsDisplay = true } }
    /// Called after every layout with the bubble's new size (its window positions it next to the character).
    var onLayout: ((NSSize) -> Void)?

    private(set) var isAsking = false
    /// Daily-chat mode: the input box stays in the bubble and her replies appear above it.
    private(set) var isChatting = false
    var onChatSend: ((String) -> Void)?
    var onChatClosed: (() -> Void)?
    private var chatTimer: Timer?
    private weak var chatParent: NSView?
    private var onAnswer: ((String?) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .aqua)   // the bubble is always white: keep controls readable in dark mode
        wantsLayer = true
        alphaValue = 0
        isHidden = true
        label.font = .systemFont(ofSize: 14)
        label.textColor = .black
        label.alignment = .center
        label.isSelectable = false
        label.preferredMaxLayoutWidth = Self.maxTextWidth
        addSubview(label)

        field.placeholderString = "Type your answer…"
        field.isHidden = true
        field.delegate = self
        field.target = self
        field.action = #selector(submitField)
        addSubview(field)

        sendButton.bezelStyle = .rounded
        sendButton.target = self
        sendButton.action = #selector(submitField)
        sendButton.isHidden = true
        addSubview(sendButton)

        closeButton.isBordered = false
        closeButton.font = .systemFont(ofSize: 11)
        closeButton.contentTintColor = .darkGray
        closeButton.target = self
        closeButton.action = #selector(dismiss)
        closeButton.isHidden = true
        addSubview(closeButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Plain speech should not swallow clicks; the asking UI must receive them.
    override func hitTest(_ point: NSPoint) -> NSView? { (isAsking || isChatting) ? super.hitTest(point) : nil }

    // MARK: Speech

    func show(_ text: String, in parent: NSView, topInset: CGFloat = 8) {
        guard !isAsking else { return }   // never replace a pending question
        if isChatting {                    // her reply in the chat bubble; the input box stays
            layoutContent(text: text, choices: [], asking: true, in: parent, topInset: topInset)
            present()
            restartChatTimer()
            return
        }
        layoutContent(text: text, choices: [], asking: false, in: parent, topInset: topInset)
        present()
        hideTimer?.invalidate()
        hideTimer = Timer.scheduledTimer(withTimeInterval: max(4, Double(text.count) * 0.07) * Settings.shared.bubbleLinger, repeats: false) { [weak self] _ in
            self?.hide()
        }
    }

    func hide() {
        guard !isAsking, !isChatting else { return }
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; animator().alphaValue = 0 },
                                             completionHandler: { [weak self] in if self?.alphaValue == 0 { self?.isHidden = true } })
    }

    // MARK: Chatting

    /// Opens the chat bubble: `prompt` on top, an input box below. Sends go to `onChatSend`; it closes on ✕, Esc
    /// or after two quiet minutes.
    func openChat(_ prompt: String, in parent: NSView, topInset: CGFloat = 8) {
        guard !isAsking else { return }
        hideTimer?.invalidate()
        isChatting = true
        chatParent = parent
        field.stringValue = ""
        field.placeholderString = "Say something…"
        layoutContent(text: prompt, choices: [], asking: true, in: parent, topInset: topInset)
        present()
        window?.makeFirstResponder(field)
        restartChatTimer()
    }

    /// Test hook: type `text` into the chat box and press Send.
    func debugSubmit(_ text: String) {
        guard isChatting else { return }
        field.stringValue = text
        submitField()
    }

    func endChat() {
        guard isChatting else { return }
        isChatting = false
        chatTimer?.invalidate()
        field.isHidden = true; sendButton.isHidden = true; closeButton.isHidden = true
        window?.makeFirstResponder(nil)
        hide()
        onChatClosed?()
    }

    /// Shows a "thinking" placeholder while her reply is on its way.
    private func showWaiting() {
        guard let parent = chatParent else { return }
        layoutContent(text: "…", choices: [], asking: true, in: parent, topInset: 8)
    }

    private func restartChatTimer() {
        chatTimer?.invalidate()
        chatTimer = Timer.scheduledTimer(withTimeInterval: 120, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.endChat() }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }   // Esc
        return false
    }

    // MARK: Asking

    /// Shows `question` with an input box (and optional choice buttons). `completion` gets the answer, or nil if dismissed.
    func ask(_ question: String, choices: [String], placeholder: String?, in parent: NSView,
             topInset: CGFloat = 8, completion: @escaping (String?) -> Void) {
        if isAsking { finish(nil) }
        hideTimer?.invalidate()
        isAsking = true
        if isChatting { isChatting = false; chatTimer?.invalidate(); onChatClosed?() }   // a question replaces the chat
        onAnswer = completion
        field.stringValue = ""
        field.placeholderString = placeholder ?? "Type your answer…"
        layoutContent(text: question, choices: choices, asking: true, in: parent, topInset: topInset)
        present()
        window?.makeFirstResponder(field)
    }

    /// Ends asking without calling the completion (used when the answer came from elsewhere).
    func endAsk() {
        isAsking = false
        onAnswer = nil
        field.isHidden = true; sendButton.isHidden = true; closeButton.isHidden = true
        choiceButtons.forEach { $0.removeFromSuperview() }
        choiceButtons = []
        window?.makeFirstResponder(nil)
        hide()
    }

    private func finish(_ answer: String?) {
        let cb = onAnswer
        endAsk()
        cb?(answer)
    }

    @objc private func submitField() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if isAsking { finish(text); return }
        if isChatting {
            field.stringValue = ""
            showWaiting()
            restartChatTimer()
            onChatSend?(text)
        }
    }

    @objc private func dismiss() {
        if isAsking { finish(nil) } else if isChatting { endChat() }
    }

    @objc private func choose(_ sender: NSButton) { finish(sender.title) }

    // MARK: Layout

    private func present() {
        needsDisplay = true
        isHidden = false
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; animator().alphaValue = 1 }
    }

    private func layoutContent(text: String, choices: [String], asking: Bool, in parent: NSView, topInset: CGFloat) {
        label.stringValue = text
        let textSize = label.sizeThatFits(NSSize(width: Self.maxTextWidth, height: .greatestFiniteMagnitude))
        let contentW = asking ? Self.maxTextWidth : min(Self.maxTextWidth, ceil(textSize.width))
        let w = contentW + pad * 2
        let labelH = ceil(textSize.height)

        // Bottom-up: tail, input row, choice rows, label.
        var y = tail + pad
        if asking {
            let rowH: CGFloat = 24
            sendButton.sizeToFit()
            let sendW = max(56, sendButton.frame.width)
            sendButton.frame = NSRect(x: w - pad - sendW, y: y - 2, width: sendW, height: rowH + 4)
            field.frame = NSRect(x: pad, y: y, width: w - pad * 2 - sendW - 6, height: rowH)
            field.isHidden = false; sendButton.isHidden = false; closeButton.isHidden = false
            y += rowH + 8

            choiceButtons.forEach { $0.removeFromSuperview() }
            choiceButtons = choices.map { c in
                let b = NSButton(title: c, target: self, action: #selector(choose(_:)))
                b.bezelStyle = .rounded
                b.sizeToFit()
                addSubview(b)
                return b
            }
            // Flow the choice buttons into rows from the top down, then place the block above the input row.
            var rows: [[NSButton]] = [[]]
            var rowW: CGFloat = 0
            for b in choiceButtons {
                if rowW + b.frame.width > contentW, !rows[rows.count - 1].isEmpty { rows.append([]); rowW = 0 }
                rows[rows.count - 1].append(b); rowW += b.frame.width + 6
            }
            for row in rows.reversed() where !row.isEmpty {
                var x = pad
                for b in row { b.frame.origin = NSPoint(x: x, y: y); x += b.frame.width + 6 }
                y += 30
            }
            if !choiceButtons.isEmpty { y += 2 }
        } else {
            field.isHidden = true; sendButton.isHidden = true; closeButton.isHidden = true
            choiceButtons.forEach { $0.removeFromSuperview() }
            choiceButtons = []
        }
        label.frame = NSRect(x: pad, y: y, width: w - pad * 2, height: labelH)
        let h = y + labelH + pad
        closeButton.frame = NSRect(x: w - 22, y: h - 20, width: 18, height: 16)
        frame = NSRect(x: 0, y: 0, width: w, height: h)
        onLayout?(frame.size)
    }

    override func draw(_ dirtyRect: NSRect) {
        let body = NSRect(x: 0, y: tail, width: bounds.width, height: bounds.height - tail)
        let path = NSBezierPath(roundedRect: body.insetBy(dx: 1, dy: 1), xRadius: 14, yRadius: 14)
        switch tailEdge {
        case .bottom:
            let cx = min(max(tailPosition ?? bounds.midX, 22), bounds.width - 22)
            path.move(to: NSPoint(x: cx - 8, y: tail + 1))
            path.line(to: NSPoint(x: cx, y: 1))
            path.line(to: NSPoint(x: cx + 8, y: tail + 1))
        case .left, .right:
            // Sideways tail drawn just inside the body edge, pointing at her.
            let y = min(max(tailPosition ?? body.midY, body.minY + 20), body.maxY - 20)
            let x0: CGFloat = tailEdge == .left ? 1 : bounds.width - 1
            let dir: CGFloat = tailEdge == .left ? 1 : -1
            path.move(to: NSPoint(x: x0 + dir * 1, y: y + 8))
            path.line(to: NSPoint(x: x0 - dir * 0, y: y))
            path.line(to: NSPoint(x: x0 + dir * 1, y: y - 8))
        }
        NSColor(calibratedWhite: 1, alpha: 0.96).setFill()
        path.fill()
        NSColor(calibratedWhite: 0.25, alpha: 1).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}
