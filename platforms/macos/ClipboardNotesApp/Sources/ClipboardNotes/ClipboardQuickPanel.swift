import AppKit
import ApplicationServices
import os

final class ClipboardQuickPanel: NSPanel, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenFullPanel: (() -> Void)?
    private let searchField = NSSearchField()
    private let table = QuickClipboardTable()
    private let scroll = NSScrollView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let copyButton = NSButton(title: "粘贴并返回 ↵", target: nil, action: nil)
    private let permissionRow = NSStackView()
    private let permissionButton = NSButton(title: "前往授权", target: nil, action: nil)
    private let search: (String) -> [HistoryItem]?
    private let pasteboard: NSPasteboard
    private let canPostKeyboardEvents: () -> Bool
    private var permissionRefreshTimer: Timer?
    private var showsPermissionStatus = false
    private var lastLoggedPermission: Bool?
    private static let permissionLog = Logger(subsystem: "com.clipboardnotes.app", category: "PastePermission")
    private var entries: [HistoryItem] = []
    private var previousApplication: NSRunningApplication?
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    init(search: @escaping (String) -> [HistoryItem]? = ClipboardQuickPanel.searchHistory,
         pasteboard: NSPasteboard = .general,
         canPostKeyboardEvents: @escaping () -> Bool = { CGPreflightPostEventAccess() }) {
        self.search = search
        self.pasteboard = pasteboard
        self.canPostKeyboardEvents = canPostKeyboardEvents
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 376), styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        delegate = self
        setupUI()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshHistoryIfVisible), name: .clipboardHistoryDeleted, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshHistoryIfVisible), name: .clipboardFavoritesChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidBecomeActive), name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    override var canBecomeKey: Bool { true }

    nonisolated static func searchHistory(_ query: String) -> [HistoryItem]? {
        RustCore.shared.searchHistory(query: query, limit: 50, scope: .recent)
    }

    private func setupUI() {
        let root = GlassPanelView()
        contentView = root

        searchField.placeholderString = "搜索剪贴板…"
        searchField.controlSize = .large
        searchField.font = .systemFont(ofSize: 14)
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.setAccessibilityLabel("搜索剪贴板历史")
        searchField.setAccessibilityHelp("输入搜索，方向键选择，回车直接粘贴，Esc 关闭")
        let fullButton = NSButton(image: NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: "打开完整面板") ?? NSImage(), target: self, action: #selector(openFullPanel))
        Theme.styleToolbarButton(fullButton)
        fullButton.contentTintColor = Theme.textSecondary
        fullButton.toolTip = "打开完整面板（便签与设置）"
        fullButton.setAccessibilityLabel("打开完整面板")
        let separator = NSView()
        separator.wantsLayer = true
        separator.layer?.setThemeBackground(Theme.border)

        table.headerView = nil
        table.rowHeight = 46
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.style = .inset
        table.backgroundColor = .clear
        Theme.styleCard(scroll)
        scroll.layer?.masksToBounds = true
        table.selectionHighlightStyle = .regular
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.minWidth = 0
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onPaste = { [weak self] in self?.pasteSelection() }
        table.onCopy = { [weak self] in self?.copySelectionOnly() }
        table.onDismiss = { [weak self] in self?.dismiss(returnFocus: true) }
        table.setAccessibilityLabel("剪贴板历史，选择后回车直接粘贴")
        scroll.documentView = table
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false

        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = Theme.textSecondary
        emptyLabel.identifier = NSUserInterfaceItemIdentifier("quick-empty")
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = Theme.textSecondary
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.toolTip = "↑↓ 选择 · 回车直接粘贴 · ⌘C 仅复制 · Esc 关闭"
        copyButton.bezelStyle = .rounded
        copyButton.bezelColor = Theme.accent
        copyButton.target = self
        copyButton.action = #selector(pasteSelection)
        copyButton.setAccessibilityLabel("粘贴所选内容到原应用")
        let permissionLabel = NSTextField(wrappingLabelWithString: "系统尚未允许此版本直接粘贴")
        permissionLabel.font = .systemFont(ofSize: 11)
        permissionLabel.textColor = .systemOrange
        permissionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        permissionButton.bezelStyle = .rounded
        permissionButton.target = self
        permissionButton.action = #selector(openAccessibilitySettings)
        permissionButton.setAccessibilityHelp("查看授权步骤；已开启仍无效时，可重新添加当前应用")
        permissionRow.orientation = .horizontal
        permissionRow.alignment = .centerY
        permissionRow.spacing = 8
        permissionRow.addArrangedSubview(permissionLabel)
        permissionRow.addArrangedSubview(permissionButton)
        permissionRow.isHidden = true
        let actions = NSStackView(views: [statusLabel, copyButton])
        actions.alignment = .centerY
        actions.spacing = 8
        let footer = NSStackView(views: [permissionRow, actions])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 6
        footer.detachesHiddenViews = true
        for item in [searchField, fullButton, separator, scroll, emptyLabel, footer] {
            item.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(item)
        }
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            searchField.heightAnchor.constraint(equalToConstant: 30),
            searchField.trailingAnchor.constraint(equalTo: fullButton.leadingAnchor, constant: -8),
            fullButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            fullButton.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
            fullButton.widthAnchor.constraint(equalToConstant: 32),
            fullButton.heightAnchor.constraint(equalToConstant: 32),
            separator.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            emptyLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            permissionRow.widthAnchor.constraint(equalTo: footer.widthAnchor),
            actions.widthAnchor.constraint(equalTo: footer.widthAnchor)
        ])
    }

    func show() {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApplication = frontmost?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : frontmost
        searchField.stringValue = ""
        refreshPastePermission()
        let size = NSSize(width: 400, height: 376)
        let frame = AppSettings.shared.panelDisplayMode == .fixed
            ? AppSettings.shared.fixedPosition.panelFrame(in: screen.visibleFrame, size: size)
            : NotchPanel.frame(near: pointer, in: screen.visibleFrame, size: size)
        setFrame(frame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        searchField.selectText(nil)
        reloadResults()
        startObservingPastePermission()
    }

    func dismiss(returnFocus: Bool) {
        let previous = previousApplication
        previousApplication = nil
        entries.removeAll()
        table.reloadData()
        orderOut(nil)
        if returnFocus, NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previous?.activate(options: [])
        }
    }

    override func orderOut(_ sender: Any?) {
        stopObservingPastePermission()
        super.orderOut(sender)
    }

    override func close() {
        stopObservingPastePermission()
        super.close()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshPastePermission() }
    func windowDidResignKey(_ notification: Notification) {
        if !CaptureSession.shared.isActive { dismiss(returnFocus: false) }
    }
    override func cancelOperation(_ sender: Any?) { dismiss(returnFocus: true) }

    func controlTextDidChange(_ notification: Notification) { reloadResults() }

    // 快捷面板只取前 50 条，避免历史较多时影响交互响应。
    private func reloadResults(preservingSelection: Bool = false) {
        let previousRow = preservingSelection ? table.selectedRow : 0
        let previousID = preservingSelection && entries.indices.contains(previousRow) ? entries[previousRow].id : nil
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = search(query)
        entries = result ?? []
        table.reloadData()
        emptyLabel.isHidden = !entries.isEmpty
        emptyLabel.stringValue = result == nil ? "读取失败，请重新打开重试" :
            (query.isEmpty ? "还没有剪贴板记录\n复制一段文字，它就会出现在这里" : "没有匹配的内容\n试试其他关键词，或清空搜索")
        if !entries.isEmpty {
            let row = previousID.flatMap { id in entries.firstIndex { $0.id == id } }
                ?? min(max(previousRow, 0), entries.count - 1)
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        copyButton.isEnabled = !entries.isEmpty
        showDefaultStatus()
    }

    private func showDefaultStatus() {
        showsPermissionStatus = false
        statusLabel.textColor = Theme.textSecondary
        statusLabel.stringValue = "\(entries.count == 50 ? "前 50" : "\(entries.count)") 条 · ↑↓ 选择 · ↵ 粘贴 · ⌘C 复制"
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.moveDown(_:)): moveSelection(1)
        case #selector(NSResponder.moveUp(_:)): moveSelection(-1)
        case #selector(NSResponder.insertNewline(_:)): pasteSelection()
        case #selector(NSResponder.cancelOperation(_:)): dismiss(returnFocus: true)
        default: return false
        }
        return true
    }

    private func moveSelection(_ offset: Int) {
        guard !entries.isEmpty else { return }
        let row = min(max(table.selectedRow + offset, 0), entries.count - 1)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0 else { return }
        pasteSelection()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if (firstResponder as? NSTextView)?.hasMarkedText() == true {
            return super.performKeyEquivalent(with: event)
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if modifiers == .command, event.keyCode == 8 {
            copySelectionOnly()
            return true
        }
        if modifiers == .command, event.keyCode == 51, entries.indices.contains(table.selectedRow) {
            deleteEntry(id: entries[table.selectedRow].id)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func deleteEntry(id: String) {
        guard RustCore.shared.deleteHistoryEntry(id: id) else {
            showsPermissionStatus = false
            statusLabel.textColor = .systemRed
            statusLabel.stringValue = "删除失败，请重试"
            return
        }
        NotificationCenter.default.post(name: .clipboardHistoryDeleted, object: nil, userInfo: ["id": id])
    }

    @objc func refreshHistoryIfVisible() {
        guard isVisible else { return }
        reloadResults(preservingSelection: true)
    }

    @objc private func pasteSelection() {
        guard copySelectedContent() != nil else { return }
        let destination = previousApplication

        guard let destination else {
            dismiss(returnFocus: false)
            return
        }

        guard refreshPastePermission() else {
            showsPermissionStatus = true
            statusLabel.textColor = .systemOrange
            statusLabel.stringValue = "已复制，可手动 ⌘V 粘贴"
            return
        }

        dismiss(returnFocus: true)
        Self.activateAndPaste(into: destination)
    }

    private func copySelectionOnly() {
        guard copySelectedContent() != nil else { return }
        showsPermissionStatus = false
        statusLabel.textColor = Theme.textSecondary
        statusLabel.stringValue = "已复制到剪贴板 · 可在原应用按 ⌘V 粘贴"
    }

    @discardableResult
    private func copySelectedContent() -> String? {
        guard entries.indices.contains(table.selectedRow) else { return nil }
        let content = entries[table.selectedRow].content
        guard ClipboardMonitor.write(content: content, kind: entries[table.selectedRow].kind, to: pasteboard) else {
            showsPermissionStatus = false
            statusLabel.stringValue = "复制失败，请重试"
            statusLabel.textColor = .systemRed
            return nil
        }
        return content
    }

    @discardableResult
    private func refreshPastePermission() -> Bool {
        // Check the capability used by CGEvent.post, without prompting for access.
        let granted = canPostKeyboardEvents()
        if lastLoggedPermission != granted {
            let accessibilityTrusted = AXIsProcessTrusted()
            Self.permissionLog.notice("Paste access: postEvents=\(granted, privacy: .public), accessibility=\(accessibilityTrusted, privacy: .public)")
            lastLoggedPermission = granted
        }
        permissionRow.isHidden = granted
        if granted && showsPermissionStatus {
            showDefaultStatus()
        }
        return granted
    }

    @objc private func applicationDidBecomeActive() {
        guard isVisible else { return }
        refreshPastePermission()
    }

    private func startObservingPastePermission() {
        guard permissionRefreshTimer == nil else { return }
        // System Settings can change consent while this floating panel is visible.
        // Only poll while open; orderOut/close stop all permission polling.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            let keepObserving = MainActor.assumeIsolated {
                guard let self else { return false }
                guard self.isVisible else {
                    self.permissionRefreshTimer = nil
                    return false
                }
                self.refreshPastePermission()
                return true
            }
            if !keepObserving { timer.invalidate() }
        }
        timer.tolerance = 0.2
        permissionRefreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopObservingPastePermission() {
        permissionRefreshTimer?.invalidate()
        permissionRefreshTimer = nil
    }

    static func permissionSettingsLocation(for version: OperatingSystemVersion) -> String {
        if (version.majorVersion, version.minorVersion) >= (27, 3) {
            return "隐私与安全 → 系统与 App 保护覆盖"
        }
        return version.majorVersion == 27 ? "隐私与安全 → 设备控制与数据访问" : "隐私与安全性 → 辅助功能"
    }

    @objc private func openAccessibilitySettings() {
        guard !refreshPastePermission() else { return }
        let alert = NSAlert()
        alert.messageText = "允许 note-todo 直接粘贴"
        let location = Self.permissionSettingsLocation(for: ProcessInfo.processInfo.operatingSystemVersion)
        alert.informativeText = """
        直接粘贴需要向原应用发送 ⌘V。请在“\(location)”中为 note-todo 授权。系统提供的控制权限可能允许访问其他应用的数据。如果只复制，可以不授权。

        若列表中已有 note-todo 但授权无效，请移除旧条目，再添加当前运行的应用。
        \(Bundle.main.bundleURL.path)

        返回快捷面板后会自动检查权限。必要时退出并重新打开 note-todo。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "在访达中显示应用")
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                // Register this exact running copy, without changing TCC ourselves.
                _ = CGRequestPostEventAccess()
                let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                if NSWorkspace.shared.open(url) { self.dismiss(returnFocus: false) }
            } else if response == .alertSecondButtonReturn {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                self.dismiss(returnFocus: false)
            }
        }
    }

    private static func activateAndPaste(into destination: NSRunningApplication, attempt: Int = 0) {
        guard !destination.isTerminated else { return }
        if #available(macOS 14, *) { destination.activate(options: []) }
        else { destination.activate(options: [.activateIgnoringOtherApps]) }

        let isDestinationActive = NSWorkspace.shared.frontmostApplication?.processIdentifier == destination.processIdentifier
        if isDestinationActive {
            let source = CGEventSource(stateID: .combinedSessionState)
            let pasteDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
            let pasteUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
            pasteDown?.flags = .maskCommand
            pasteUp?.flags = .maskCommand
            pasteDown?.post(tap: .cghidEventTap)
            pasteUp?.post(tap: .cghidEventTap)
            return
        }

        guard attempt < 20 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            activateAndPaste(into: destination, attempt: attempt + 1)
        }
    }

    @objc private func openFullPanel() {
        dismiss(returnFocus: false)
        onOpenFullPanel?()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("quick-entry")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? QuickClipboardCell) ?? QuickClipboardCell()
        cell.identifier = identifier
        let entry = entries[row]
        cell.onDelete = { [weak self, id = entry.id] in self?.deleteEntry(id: id) }
        cell.preview.stringValue = entry.preview.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        cell.metadata.stringValue = "\(entry.isFavorite ? "已收藏 · " : "")\(dateFormatter.string(from: entry.timestamp))"
        cell.thumbnail.image = entry.kind == "image"
            ? Data(base64Encoded: entry.content).flatMap { NSImage(data: $0) }
            : NSImage(systemSymbolName: "doc.text", accessibilityDescription: "文本")
        cell.toolTip = entry.kind == "image" ? "图片 · 回车粘贴，⌘C 复制" : String(entry.content.prefix(2000))
        cell.setAccessibilityLabel("\(cell.preview.stringValue)，\(cell.metadata.stringValue)")
        return cell
    }
}

private final class QuickClipboardTable: NSTableView {
    var onPaste: (() -> Void)?
    var onCopy: (() -> Void)?
    var onDismiss: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if [36, 76].contains(event.keyCode) { onPaste?(); return }
            if event.keyCode == 53 { onDismiss?(); return }
        }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.keyCode == 8 {
            onCopy?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class QuickClipboardCell: NSTableCellView {
    var onDelete: (() -> Void)?
    private let deleteButton = NSButton()
    @objc private func deleteClicked() { onDelete?() }
    let thumbnail = NSImageView()
    let preview = ClipboardPreviewLabel(labelWithString: "")
    let metadata = ClipboardPreviewLabel(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: "删除这条记录")
        deleteButton.isBordered = false
        deleteButton.target = self
        deleteButton.action = #selector(deleteClicked)
        deleteButton.toolTip = "删除这条记录（⌘⌫ 删除所选记录）"
        deleteButton.setAccessibilityLabel("删除这条剪贴板记录")
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(deleteButton)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        thumbnail.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnail)
        preview.font = .systemFont(ofSize: 13)
        preview.lineBreakMode = .byTruncatingTail
        metadata.font = .systemFont(ofSize: 11)
        metadata.lineBreakMode = .byTruncatingTail
        for label in [preview, metadata] {
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        textField = preview
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 34),
            thumbnail.heightAnchor.constraint(equalToConstant: 34),
            preview.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 8),
            preview.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -6),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 28),
            deleteButton.heightAnchor.constraint(equalToConstant: 28),
            preview.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            metadata.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            metadata.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            metadata.topAnchor.constraint(equalTo: preview.bottomAnchor, constant: 3)
        ])
        refreshColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { refreshColors() } }
    private func refreshColors() {
        preview.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : Theme.textPrimary
        metadata.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : Theme.textSecondary
    }
}
