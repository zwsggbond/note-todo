import AppKit

/// Results stay editable independently of the main panel and never replace a
/// partially edited note. No source image is kept after the request finishes.
@MainActor
final class TextExtractionPanel: NSPanel, NSWindowDelegate {
    static var onDraft: ((String) -> Bool)?
    static var onCopy: ((String) -> Bool)?
    private static var active: [ObjectIdentifier: TextExtractionPanel] = [:]

    @discardableResult
    static func open(_ input: OfflineText.Input) -> TextExtractionPanel {
        let panel = present()
        panel.recognize(input)
        return panel
    }

    static func openRecognized(_ text: String) {
        let panel = present()
        panel.indicator.stopAnimation(nil)
        panel.displayText(text)
    }

    private static func present() -> TextExtractionPanel {
        let panel = TextExtractionPanel()
        active[ObjectIdentifier(panel)] = panel
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        return panel
    }

    private let status = NSTextField(labelWithString: "正在本机识别…")
    private let indicator = NSProgressIndicator()
    private let editor = NSTextView()
    private let copyButton = NSButton(title: "复制文字", target: nil, action: nil)
    private let noteButton = NSButton(title: "新建便签", target: nil, action: nil)
    private var work: Task<Void, Never>?
    private var original: String?
    private var edited: Bool { original.map { result != $0 } ?? false }

    static func confirmTermination() -> Bool {
        guard active.values.contains(where: { $0.edited }) else { return true }
        return confirmDiscard("退出并丢弃修改过的识别文字？")
    }

    private static func confirmDiscard(_ title: String) -> Bool {
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = "可以先复制文字或转为便签。"
        dialog.addButton(withTitle: "返回")
        dialog.addButton(withTitle: "丢弃修改")
        return dialog.runModal() == .alertSecondButtonReturn
    }

    var result: String { editor.string }
    var isProcessing: Bool { work != nil }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 510, height: 350),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "提取文字"
        hidesOnDeactivate = false
        level = .floating
        delegate = self
        contentMinSize = NSSize(width: 340, height: 210)
        let root = NSView()
        contentView = root
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        editor.isRichText = false
        editor.isEditable = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = .width
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 10, height: 10)
        editor.font = .systemFont(ofSize: 15)
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.setAccessibilityLabel("识别文字，可编辑")
        scroll.documentView = editor
        indicator.style = .spinning
        indicator.controlSize = .small
        indicator.isDisplayedWhenStopped = false
        indicator.startAnimation(nil)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [indicator, status])
        let buttons = NSStackView(views: [noteButton, copyButton])
        copyButton.keyEquivalent = "\r"
        copyButton.target = self
        copyButton.action = #selector(copyResult)
        noteButton.target = self
        noteButton.action = #selector(startNote)
        for button in [noteButton, copyButton] {
            button.bezelStyle = .rounded
            button.isEnabled = false
        }
        for view in [header, scroll, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            header.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    private func recognize(_ input: OfflineText.Input) {
        let hint = Task { @MainActor [weak self] in
            try await Task.sleep(for: .seconds(2))
            self?.status.stringValue = "正在本机识别，首次加载可能需要几十秒。关闭窗口可取消。"
        }
        work = Task { [weak self] in
            defer {
                hint.cancel()
                self?.indicator.stopAnimation(nil)
                self?.work = nil
            }
            do {
                let result = try await OfflineText.shared.extract(input) { [weak self] index, total in
                    guard total > 1 else { return }
                    Task { @MainActor in
                        guard let self, self.work != nil else { return }
                        self.status.stringValue = "正在识别第 \(index) / \(total) 段…"
                    }
                }
                try Task.checkCancellation()
                guard let self else { return }
                displayText(result)
            } catch is CancellationError {
                return
            } catch {
                self?.status.stringValue = "无法提取文字"
                self?.editor.string = error.localizedDescription
            }
        }
    }

    private func displayText(_ text: String) {
        original = text
        editor.string = text
        editor.isEditable = true
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        status.stringValue = "可编辑文字，选中一部分即可只复制选区。"
        copyButton.isEnabled = true
        noteButton.isEnabled = true
        makeFirstResponder(editor)
    }

    @objc func copyResult() {
        guard editor.isEditable, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        let text = range.length == 0 ? result : (result as NSString).substring(with: range)
        guard !text.isEmpty else { return }
        status.stringValue = Self.onCopy?(text) == true ? "已复制" : "复制失败，请重试。"
    }

    @objc func startNote() {
        guard editor.isEditable, !editor.hasMarkedText(),
              !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if Self.onDraft?(result) == true { close() }
        else { status.stringValue = "当前草稿已保留，请先保存或取消编辑。" }
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        !edited || Self.confirmDiscard("丢弃修改过的识别文字？")
    }
    func windowWillClose(_ notification: Notification) {
        work?.cancel()
        Self.active.removeValue(forKey: ObjectIdentifier(self))
    }
}
