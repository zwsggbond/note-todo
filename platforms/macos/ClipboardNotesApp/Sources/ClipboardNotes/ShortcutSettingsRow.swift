import AppKit

/// A compact row in Settings → Screenshot. Only the pending edit expands.
@MainActor
final class CaptureShortcutControls: NSStackView {
    enum Binding {
        case global(CaptureCommand)
        case local(CaptureKey)

        var title: String {
            switch self {
            case .global(let command): command.title
            case .local(let key): key.title
            }
        }

        var preset: ClipboardShortcut {
            switch self {
            case .global(let command): command.preset
            case .local(let key): key.preset
            }
        }

        @MainActor var saved: ClipboardShortcut {
            switch self {
            case .global(let command): AppSettings.shared[command]
            case .local(let key): CaptureKeyMap.shared[key]
            }
        }

        @MainActor func save(_ shortcut: ClipboardShortcut) -> String? {
            switch self {
            case .global(let command):
                guard command.hotkey.apply(shortcut, checkCaptureKeys: true) else {
                    return command.hotkey.errorMessage ?? "快捷键未能生效。"
                }
                AppSettings.shared[command] = shortcut
                return nil
            case .local(let key):
                return CaptureKeyMap.shared.save(shortcut, for: key)
            }
        }
    }

    let binding: Binding
    let recorder = ShortcutRecorder()
    let toggle = NSSwitch()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let pending = NSStackView()
    private var failure: String?

    init(_ binding: Binding) {
        self.binding = binding
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 3
        let title = binding.title
        if case .global(let command) = binding { failure = command.hotkey.errorMessage }

        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13)
        label.textColor = Theme.textPrimary
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        if case .global = binding {
            recorder.recordsEscape = true
            recorder.setAccessibilityHelp("按单键或组合键录制，再点录制框取消。录制后点击应用保存。")
        }
        recorder.compact = true
        recorder.font = .systemFont(ofSize: 12, weight: .medium)
        recorder.shortcut = binding.saved
        recorder.setAccessibilityLabel("录制" + title + "快捷键")
        recorder.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recorder.cell?.lineBreakMode = .byTruncatingMiddle
        recorder.onChange = { [weak self] in
            guard let self else { return }
            if recorder.isRecording { failure = nil }
            refresh()
        }
        toggle.controlSize = .small
        toggle.target = self
        toggle.action = #selector(toggleChanged)
        toggle.setAccessibilityLabel("启用" + title + "快捷键")
        toggle.identifier = NSUserInterfaceItemIdentifier("启用" + title + "快捷键")
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        let reset = NSButton(image: NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: "恢复默认")!,
                             target: self, action: #selector(resetShortcut))
        reset.isBordered = false
        reset.contentTintColor = Theme.textSecondary
        reset.toolTip = "恢复默认 · " + binding.preset.displayName + (binding.preset.enabled ? "" : "（关闭）")
        reset.setAccessibilityLabel("恢复" + title + "默认快捷键")
        let main = NSView()
        for item in [label, recorder, toggle, reset] {
            item.translatesAutoresizingMaskIntoConstraints = false
            main.addSubview(item)
            item.centerYAnchor.constraint(equalTo: main.centerYAnchor).isActive = true
        }
        // Keep every column aligned even with legacy scrollbars at the 320 pt minimum.
        let preferred = recorder.widthAnchor.constraint(equalTo: main.widthAnchor, multiplier: 0.285)
        preferred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            preferred, recorder.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
            recorder.widthAnchor.constraint(lessThanOrEqualToConstant: 128),
            label.leadingAnchor.constraint(equalTo: main.leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: recorder.leadingAnchor, constant: -4),
            recorder.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -6),
            toggle.trailingAnchor.constraint(equalTo: reset.leadingAnchor, constant: -4),
            reset.trailingAnchor.constraint(equalTo: main.trailingAnchor),
            reset.widthAnchor.constraint(equalToConstant: 20), reset.heightAnchor.constraint(equalToConstant: 26),
            main.heightAnchor.constraint(equalToConstant: 30)
        ])

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelEdit))
        let apply = NSButton(title: "应用", target: self, action: #selector(applyShortcut))
        pending.addArrangedSubview(cancel)
        pending.addArrangedSubview(apply)
        pending.distribution = .fillEqually
        status.font = .systemFont(ofSize: 12)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for row in [main, status, pending] {
            row.translatesAutoresizingMaskIntoConstraints = false
            addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refresh() {
        let saved = binding.saved
        toggle.state = saved.enabled ? .on : .off
        let changed = saved.keyCode != recorder.shortcut.keyCode || saved.modifiers != recorder.shortcut.modifiers
        pending.isHidden = !changed || recorder.isRecording
        status.textColor = failure == nil ? Theme.textSecondary : .systemRed
        if recorder.isRecording {
            status.stringValue = recorder.recordsEscape ? "按单键或组合键，再点录制框取消。" : "请按新快捷键，Esc 取消。"
        } else if let failure {
            status.stringValue = failure
        } else if changed {
            status.stringValue = "当前为 " + saved.displayName + (saved.enabled ? "" : "（关闭）")
        } else {
            status.stringValue = ""
        }
        status.isHidden = status.stringValue.isEmpty
        if window != nil && !status.isHidden {
            window?.contentView?.layoutSubtreeIfNeeded()
            scrollToVisible(bounds.insetBy(dx: 0, dy: -4))
        }
    }

    private func save(_ shortcut: ClipboardShortcut) {
        recorder.cancelRecording()
        failure = binding.save(shortcut)
        if failure == nil { recorder.shortcut = binding.saved }
        refresh()
    }

    @objc private func toggleChanged() {
        var candidate = toggle.state == .on ? recorder.shortcut : binding.saved
        candidate.enabled = toggle.state == .on
        save(candidate)
    }

    @objc private func applyShortcut() {
        var candidate = recorder.shortcut
        candidate.enabled = binding.saved.enabled
        save(candidate)
    }

    @objc private func cancelEdit() {
        recorder.cancelRecording()
        recorder.shortcut = binding.saved
        failure = nil
        refresh()
    }

    @objc private func resetShortcut() { save(binding.preset) }
}
