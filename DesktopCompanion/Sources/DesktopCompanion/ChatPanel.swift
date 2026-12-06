import AppKit

final class ChatPanel: NSPanel, NSTextFieldDelegate {
    var onSend: ((String) -> Void)?
    private let input = NSTextField()
    private let history = NSTextView()

    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 300),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Chat"
        level = .floating
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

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

        let stack = NSStackView(views: [scroll, input])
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
            input.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
        contentView = content
    }

    func present() {
        center()
        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        makeFirstResponder(input)
    }

    func append(_ speaker: String, _ text: String) {
        let line = NSAttributedString(string: "\(speaker): \(text)\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor
        ])
        history.textStorage?.append(line)
        history.scrollToEndOfDocument(nil)
    }

    @objc private func send() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        append("You", text)
        onSend?(text)
    }
}
