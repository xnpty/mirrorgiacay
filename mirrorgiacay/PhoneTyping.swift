import AppKit

/// Keep the Mac's input method and drafts in a regular text view. No input is
/// sent to the phone until Send is pressed. Never store a draft between sessions.
@MainActor
final class PhoneTyping: NSWindowController, NSWindowDelegate, NSTextViewDelegate {
    let editor: NSTextView
    private let send = NSButton()
    private var onFinish: ((String?) -> Void)?

    init(initial: String, clipboardOnly: Bool, onFinish: @escaping (String?) -> Void) {
        self.onFinish = onFinish
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 368, height: 208),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.title = L("Type on iPhone", "Nhập trên iPhone")
        panel.hidesOnDeactivate = true
        let scroll = NSTextView.scrollableTextView()
        editor = scroll.documentView as! NSTextView
        super.init(window: panel)
        panel.delegate = self
        guard let root = panel.contentView else { return }
        let detail = NSTextField(wrappingLabelWithString: clipboardOnly
            ? L("Copy the text, then long-press the iPhone text field and choose Paste.",
                "Sao chép văn bản, sau đó nhấn giữ ô nhập trên iPhone rồi chọn Dán.")
            : L("Select a text field on iPhone first. Press ⌘Return to send this text.",
                "Chọn ô nhập trên iPhone trước. Nhấn ⌘Return để chuyển văn bản."))
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        detail.frame = NSRect(x: 15, y: 162, width: 338, height: 36)
        root.addSubview(detail)
        scroll.frame = NSRect(x: 16, y: 54, width: 336, height: 104)
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        editor.isRichText = false
        editor.importsGraphics = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 15)
        editor.textContainerInset = NSSize(width: 5, height: 6)
        editor.string = initial
        editor.setSelectedRange(NSRange(location: initial.utf16.count, length: 0))
        editor.delegate = self
        root.addSubview(scroll)
        let cancel = NSButton(title: L("Cancel", "Hủy"), target: self, action: #selector(cancelText))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 116, y: 10, width: 90, height: 32)
        root.addSubview(cancel)
        send.title = clipboardOnly ? L("Copy to iPhone", "Chép vào iPhone") : L("Send to iPhone", "Gửi tới iPhone")
        send.bezelStyle = .rounded
        send.bezelColor = .systemBlue
        send.frame = NSRect(x: 206, y: 10, width: 149, height: 32)
        send.keyEquivalent = "\r"
        send.keyEquivalentModifierMask = .command
        send.target = self
        send.action = #selector(sendText)
        send.isEnabled = !initial.isEmpty
        root.addSubview(send)
        panel.initialFirstResponder = editor
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    static func frame(for size: CGSize, near phone: CGRect, on visible: CGRect) -> CGRect {
        let gap: CGFloat = 12
        let preferred = phone.maxX + gap + size.width <= visible.maxX
            ? phone.maxX + gap : phone.minX - gap - size.width
        let x = max(visible.minX, min(preferred, visible.maxX - size.width))
        let y = max(visible.minY, min(phone.midY - size.height / 2, visible.maxY - size.height))
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    func present(nextTo phone: NSWindow) {
        guard let window else { return }
        let visible = (phone.screen ?? NSScreen.main)?.visibleFrame ?? phone.frame.insetBy(dx: -420, dy: -40)
        window.setFrame(Self.frame(for: window.frame.size, near: phone.frame, on: visible), display: false)
        window.level = phone.level
        showWindow(nil)
        window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) { send.isEnabled = !editor.string.isEmpty }

    @objc func sendText() {
        guard !editor.string.isEmpty else { return }
        finish(editor.string)
        close()
    }

    @objc func cancelText() { close() }
    func windowWillClose(_ notification: Notification) { finish(nil) }

    private func finish(_ value: String?) {
        let action = onFinish
        onFinish = nil
        editor.string = ""
        editor.undoManager?.removeAllActions()
        action?(value)
    }
}
