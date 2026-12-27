//
//  NotchContentViewController.swift
//  ClipboardNotes
//
//  刘海面板内容视图控制器
//  使用 Theme 语义配色，支持浅色 / 深色主题与实时切换
//

import AppKit

/// 便签数据模型
struct NoteItem: Decodable {
    let id: String
    let title: String
    let body: String
    let color: String
}

/// 视图模式
enum ViewMode: Int {
    case notes = 0      // 便签（默认）
    case clipboard = 1  // 剪贴板
}

/// 刘海面板内容视图控制器
class NotchContentViewController: NSViewController {

    private var initialNotes: [NoteItem]?
    private var storageInfo: (path: String, available: Bool)?

    init(initialNotes: [NoteItem]? = nil, storageInfo: (path: String, available: Bool)? = nil) {
        self.initialNotes = initialNotes
        self.storageInfo = storageInfo
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    // MARK: - UI 组件

    private let headerDragArea = PanelHeaderDragView()

    private lazy var pinButton: NSButton = {
        let button = NSButton()
        button.setButtonType(.toggle)
        Theme.styleToolbarButton(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(togglePin)
        return button
    }()

    private lazy var cameraButton: NSButton = {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "截图")
        button.toolTip = "截图、滚动长截图、贴图或提取文字"
        Theme.styleToolbarButton(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(startCapture)
        return button
    }()

    @objc private func startCapture() {
        guard !AppUpdater.shared.isShowingModalAlert else { return }
        CaptureSession.shared.start(.area)
    }

    private lazy var tools = Theme.toolbarGroup([cameraButton, pinButton, settingsButton])

    private lazy var shortcutButton: NSButton = {
        let button = NSButton(title: "", target: self, action: #selector(openShortcutSettings))
        button.isBordered = false
        button.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.contentTintColor = Theme.textPrimary
        button.toolTip = "配置剪贴板全局快捷键"
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private let notesTitle: NSTextField = {
        let label = NSTextField(labelWithString: "便签")
        label.font = .systemFont(ofSize: 20, weight: .semibold)
        label.textColor = Theme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var tabBar: NSSegmentedControl = {
        let control = PanelNavigation()
        control.segmentCount = 2
        control.setLabel("便签", forSegment: 0)
        control.setLabel("剪贴板", forSegment: 1)
        control.setWidth(78, forSegment: 0)
        control.setWidth(92, forSegment: 1)
        control.selectedSegment = ViewMode.notes.rawValue
        control.target = self
        control.action = #selector(tabDidChange)
        Theme.styleNavigation(control)
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }()

    /// 设置按钮
    private lazy var settingsButton: NSButton = {
        let button = NSButton()
        button.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
        Theme.styleToolbarButton(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.target = self
        button.action = #selector(toggleSettings)
        return button
    }()

    private lazy var searchField: NSSearchField = {
        let field = PanelSearchField()
        field.placeholderString = "搜索便签…"
        field.font = .systemFont(ofSize: 14)
        field.controlSize = .large
        field.sendsSearchStringImmediately = true
        field.setAccessibilityLabel("搜索当前列表")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.target = self
        field.action = #selector(searchDidChange)
        return field
    }()

    private lazy var searchRow: NSStackView = {
        let row = NSStackView(views: [searchField, notesView.addNoteButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return row
    }()

    private lazy var contentContainer: NSView = {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private lazy var notesView = NotesView()

    private var clipboardView: ClipboardView?
    private var historyNeedsRefresh = false

    private func ensureClipboardView() -> ClipboardView {
        if let clipboardView { return clipboardView }
        let history = ClipboardView(loadHistoryOnStart: initialNotes == nil, toolbar: searchRow)
        history.isHidden = currentMode != .clipboard
        history.scopeControl.isHidden = history.isHidden
        history.onChange = { [weak self] in self?.updateStatusText() }
        history.onClearSearch = notesView.onClearSearch
        attach(history, to: contentContainer)
        clipboardView = history
        return history
    }

    private func attach(_ child: NSView, to parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
        ])
    }

    private lazy var settingsView: SettingsView = {
        let view: SettingsView
        if let storageInfo {
            view = SettingsView(frame: .zero, storageInfo: storageInfo)
        } else {
            view = SettingsView()
        }
        view.onBack = { [weak self] in self?.closeSettings() }
        view.onShortcutChange = { [weak self] in self?.refreshShortcutHint() }
        view.onClearHistory = { [weak self] in
            guard let self else { return false }
            return self.clipboardView?.clearHistory() ?? RustCore.shared.clearHistory()
        }
        view.onHistoryLimitChange = { [weak self] in self?.reloadClipboardHistory() }
        view.onPanelSizeChange = { [weak self] in
            (self?.view.window as? NotchPanel)?.applyCurrentSize(useSettings: true)
        }
        return view
    }()

    private let statusBar = NSView()

    private lazy var statusLabel: NSTextField = {
        let label = NSTextField(labelWithString: "就绪")
        label.font = .systemFont(ofSize: 12)
        label.textColor = Theme.textSecondary
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    // MARK: - 状态

    private lazy var belowSearch = contentContainer.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: 6)
    private lazy var belowToolbar = contentContainer.topAnchor.constraint(equalTo: headerDragArea.bottomAnchor, constant: 6)
    private var currentMode: ViewMode = .notes
    private(set) var settingsVisible = false

    // MARK: - 生命周期

    override func loadView() {
        view = NotePanelRootView()
    }

    private final class NotePanelRootView: GlassPanelView {
        // Leave the empty search field unfocused on first open. Typing still
        // begins a search and standard keyboard navigation remains available.
        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
               let scalar = event.characters?.unicodeScalars.first, !CharacterSet.controlCharacters.contains(scalar),
               let panel = window as? NotchPanel, panel.contentController?.focusSearch() == true,
               let editor = panel.firstResponder as? NSTextView {
                editor.keyDown(with: event)
                return
            }
            super.keyDown(with: event)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setupConstraints()
        loadNotes()
        notesView.onDeleteStateChange = { [weak self] in self?.updateStatusText() }
        notesView.onChange = { [weak self] in self?.searchDidChange() }
        notesView.onClearSearch = { [weak self] in
            self?.searchField.stringValue = ""
            self?.searchDidChange()
        }
        notesView.onEditingChanged = { [weak self] in self?.updateSearchLayout() }
        notesView.onError = { [weak self] text in self?.updateStatus(text) }
        refreshFeatureAvailability()
        refreshPinButton()
    }

    // MARK: - UI 配置

    private func setupUI() {
        headerDragArea.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerDragArea)
        view.addSubview(tabBar)
        view.addSubview(notesTitle)
        view.addSubview(tools)
        view.addSubview(searchRow)
        view.addSubview(contentContainer)
        attach(notesView, to: contentContainer)
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(statusBar)
        statusBar.addSubview(statusLabel)
        statusBar.addSubview(shortcutButton)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            headerDragArea.topAnchor.constraint(equalTo: view.topAnchor),
            headerDragArea.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            headerDragArea.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerDragArea.heightAnchor.constraint(equalToConstant: 60),

            notesTitle.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            notesTitle.centerYAnchor.constraint(equalTo: headerDragArea.centerYAnchor),
            tabBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.pageInset),
            tabBar.centerYAnchor.constraint(equalTo: headerDragArea.centerYAnchor),
            tabBar.trailingAnchor.constraint(lessThanOrEqualTo: tools.leadingAnchor, constant: -8),
            tools.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.pageInset),
            tools.centerYAnchor.constraint(equalTo: headerDragArea.centerYAnchor),

            searchRow.topAnchor.constraint(equalTo: headerDragArea.bottomAnchor, constant: 2),
            searchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Theme.pageInset),
            searchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Theme.pageInset),
            searchRow.heightAnchor.constraint(equalToConstant: 34),
            notesView.addNoteButton.widthAnchor.constraint(equalToConstant: 76),
            notesView.addNoteButton.heightAnchor.constraint(equalToConstant: 34),

            belowSearch,
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
            contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            contentContainer.bottomAnchor.constraint(equalTo: statusBar.topAnchor, constant: -2),

            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 40),

            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 16),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: shortcutButton.leadingAnchor, constant: -8),
            shortcutButton.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -14),
            shortcutButton.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
        ])
    }

    // MARK: - 视图模式切换

    @objc private func tabDidChange() {
        let selected = ViewMode(rawValue: tabBar.selectedSegment) ?? .notes
        guard currentMode != selected else { return }
        currentMode = selected
        updateViewMode()
        Theme.reveal(contentContainer)
        updateStatusText()
    }

    func refreshFeatureAvailability() {
        let clipboardEnabled = AppSettings.shared.clipboardFeatureEnabled
        if !clipboardEnabled && currentMode == .clipboard {
            currentMode = .notes
        }

        let desiredSegments = clipboardEnabled ? 2 : 1
        if tabBar.segmentCount != desiredSegments {
            tabBar.segmentCount = desiredSegments
            tabBar.setLabel("便签", forSegment: 0)
            tabBar.setWidth(78, forSegment: 0)
            if clipboardEnabled {
                tabBar.setLabel("剪贴板", forSegment: 1)
                tabBar.setWidth(92, forSegment: 1)
            }
        }
        Theme.setSymbols(["note.text", "doc.on.clipboard"], on: tabBar)
        tabBar.selectedSegment = currentMode.rawValue
        shortcutButton.isHidden = !clipboardEnabled
        updateViewMode()
        updateStatusText()
        refreshShortcutHint()
    }

    private func updateSearchLayout() {
        let editing = currentMode == .notes && notesView.isEditing
        let clipboardEnabled = AppSettings.shared.clipboardFeatureEnabled
        notesTitle.isHidden = settingsVisible || clipboardEnabled
        tabBar.isHidden = settingsVisible || !clipboardEnabled
        searchRow.isHidden = settingsVisible || editing
        notesView.addNoteButton.isHidden = currentMode != .notes
        clipboardView?.scopeControl.isHidden = currentMode != .clipboard
        if editing {
            belowSearch.isActive = false
            belowToolbar.isActive = true
        } else {
            belowToolbar.isActive = false
            belowSearch.isActive = true
        }
    }

    private func updateViewMode() {
        let isNotes = currentMode == .notes
        if !isNotes { _ = ensureClipboardView() }
        updateSearchLayout()
        notesView.isHidden = !isNotes
        clipboardView?.isHidden = isNotes
        refreshHistoryIfNeeded()
        searchField.placeholderString = isNotes ? "搜索便签…" : "搜索剪贴板…"
        searchDidChange()
    }

    // MARK: - 设置切换

    @objc private func toggleSettings() {
        settingsVisible.toggle()
        if settingsView.superview == nil {
            attach(settingsView, to: view)
        } else if settingsVisible {
            settingsView.refresh()
        }
        settingsView.isHidden = !settingsVisible
        contentContainer.isHidden = settingsVisible
        statusBar.isHidden = settingsVisible
        updateSearchLayout()
        tools.isHidden = settingsVisible
        headerDragArea.isHidden = settingsVisible
        (view.window as? NotchPanel)?.settingsPresentationChanged()
        refreshHistoryIfNeeded()
        if settingsVisible {
            settingsView.focusCategory()
        } else if currentMode == .notes && notesView.isEditing {
            view.window?.makeFirstResponder(notesView.preferredInputResponder)
        } else {
            view.window?.makeFirstResponder(settingsButton)
        }
        Theme.reveal(settingsVisible ? settingsView : contentContainer)
    }

    @objc private func openShortcutSettings() {
        openSettings()
        settingsView.showClipboardCategory()
    }

    private func closeSettings() {
        if settingsVisible {
            toggleSettings()
        }
        updateStatusText()
    }

    // MARK: - 数据加载

    private func loadNotes() {
        if let initialNotes {
            notesView.loadCards(initialNotes)
        } else if let json = RustCore.shared.getNotes(),
                  let notes = try? JSONDecoder().decode([NoteItem].self, from: Data(json.utf8)) {
            notesView.loadCards(notes)
        }
    }

    // MARK: - 动作

    @objc private func togglePin() {
        guard let panel = view.window as? NotchPanel else { return }
        panel.setPinned(!panel.isPinned)
    }

    func refreshPinButton() {
        let pinned = (view.window as? NotchPanel)?.isPinned == true
        pinButton.state = pinned ? .on : .off
        pinButton.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: nil)
        pinButton.contentTintColor = pinned ? Theme.accent : Theme.textSecondary
        pinButton.layer?.setThemeBackground(pinned ? Theme.accentSoft : .clear)
        pinButton.toolTip = pinned ? "取消固定，停止边缘缩放并恢复自动收起规则" : "固定面板，鼠标离开不收起；拖动顶部移动，拖动边缘调整大小"
        pinButton.setAccessibilityLabel(pinned ? "取消固定面板" : "固定面板")
    }

    @objc private func searchDidChange() {
        let query = searchField.stringValue
        switch currentMode {
        case .notes:
            notesView.filter(query: query)
            updateStatusText()
        case .clipboard:
            clipboardView?.filter(query: query)
        }
    }

    // MARK: - 公开方法

    /// 聚焦便签新增输入框（展开面板后调用）
    func saveDraftBeforeTermination() -> Bool {
        guard notesView.hasUnsavedEdits else { return true }
        let alert = NSAlert()
        alert.messageText = "保存便签后退出？"
        alert.informativeText = "当前便签有未保存的编辑。更新需要退出应用。"
        alert.addButton(withTitle: "保存并退出")
        alert.addButton(withTitle: "取消退出")
        alert.addButton(withTitle: "不保存并退出")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return notesView.saveEditing()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func focusSearch() -> Bool {
        guard !searchRow.isHidden else { return false }
        searchField.selectText(nil)
        return true
    }

    func insertRecognizedDraft(_ text: String) -> Bool {
        guard !notesView.isEditing, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        focusNoteInput()
        notesView.draftText = text
        return true
    }

    func focusNoteInput() {
        if settingsVisible { closeSettings() }
        tabBar.selectedSegment = ViewMode.notes.rawValue
        currentMode = .notes
        updateViewMode()
        notesView.showInputForExternalFocus()
        view.window?.makeFirstResponder(notesView.preferredInputResponder)
    }

    func openClipboard() {
        guard AppSettings.shared.clipboardFeatureEnabled else { return }
        if settingsVisible { closeSettings() }
        currentMode = .clipboard
        tabBar.selectedSegment = currentMode.rawValue
        updateViewMode()
        updateStatusText()
        searchField.selectText(nil)
    }

    var isShowingClipboard: Bool { currentMode == .clipboard && !settingsVisible }

    func refreshShortcutHint() {
        if let shortcut = ClipboardHotKey.shared.activeShortcut {
            shortcutButton.title = "\(shortcut.displayName)  剪贴板"
        } else {
            shortcutButton.title = AppSettings.shared.clipboardShortcut.enabled ? "快捷键未注册" : "设置快捷键"
        }
    }

    /// 打开设置视图
    func openSettings() {
        if !settingsVisible { toggleSettings() }
    }

    func addHistoryItem(_ item: HistoryItem) {
        guard AppSettings.shared.clipboardFeatureEnabled else { return }
        ensureClipboardView().addItem(item)
    }

    func reloadClipboardHistory() {
        guard clipboardView != nil else { return }
        historyNeedsRefresh = true
        if view.window?.isVisible == true { refreshHistoryIfNeeded() }
    }

    func refreshHistoryIfNeeded() {
        guard historyNeedsRefresh, isShowingClipboard, let clipboardView else { return }
        historyNeedsRefresh = !clipboardView.reloadHistory()
    }

    func updateStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    private func updateStatusText() {
        switch currentMode {
        case .notes:
            if notesView.hasPendingDelete {
                statusLabel.stringValue = "再点红色垃圾桶确认删除"
                return
            }
            statusLabel.stringValue = notesView.canReorder
                ? "\(notesView.count) 条便签" : "找到 \(notesView.visibleCount) 条 · 搜索时暂停排序"
        case .clipboard:
            guard let clipboardView else { return }
            statusLabel.stringValue = "\(clipboardView.count) 条\(clipboardView.isShowingFavorites ? "收藏" : "历史")"
        }
    }
}

private final class PanelSearchField: NSSearchField {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard bounds.width >= 185, stringValue.isEmpty, currentEditor() == nil else { return }
        let key = NSAttributedString(string: "⌘ F", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: Theme.textSecondary
        ])
        let size = key.size()
        let badge = NSRect(x: bounds.maxX - size.width - 21, y: bounds.midY - 9,
                           width: size.width + 10, height: 18)
        Theme.textSecondary.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 5, yRadius: 5).fill()
        key.draw(at: NSPoint(x: badge.minX + 5, y: badge.midY - size.height / 2))
    }
}

/// Only the free space in the header can drag a pinned presentation.
private final class PanelHeaderDragView: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let panel = window as? NotchPanel, panel.isPinned else {
            super.mouseDown(with: event)
            return
        }
        panel.performDrag(with: event)
    }
}

// MARK: - 可复用滚动列表容器

private final class ListStackView: NSStackView {
    override var isFlipped: Bool { true }
}

private class CardListView: NSView {

    private(set) lazy var scrollView: NSScrollView = {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        return scroll
    }()

    private(set) lazy var stackView: NSStackView = {
        let stack = ListStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.cardGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 2, bottom: 6, right: 2)
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stack
    }()

    /// 添加卡片并撑满宽度
    func addCard(_ card: NSView, atTop: Bool = false) {
        card.translatesAutoresizingMaskIntoConstraints = false
        if atTop {
            stackView.insertArrangedSubview(card, at: 0)
        } else {
            stackView.addArrangedSubview(card)
        }
        // 关键：撑满 stackView 宽度（扣除 edgeInsets 左右各 2）
        card.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -4).isActive = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        addSubview(scrollView)
        scrollView.documentView = stackView
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stackView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
        ])
    }
}

// MARK: - 便签编辑与原生拖放

private final class NoteEditorTextView: NSTextView {
    var onSave: (() -> Void)?
    // NSTextView can chain through multiple initializers before the editor is ready.
    private lazy var draftUndoManager = UndoManager()
    override var undoManager: UndoManager? { draftUndoManager }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !isHiddenOrHasHiddenAncestor, !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if (event.keyCode == 36 || event.keyCode == 76), modifiers == .command {
            onSave?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

fileprivate final class NoteDragGrip: NSView, NSDraggingSource {
    static let pasteboardType = NSPasteboard.PasteboardType("app.clipboardnotes.note-order")
    weak var card: NoteCardView?
    var isEnabled = true {
        didSet {
            alphaValue = isEnabled ? 1 : 0.35
            toolTip = isEnabled ? "拖动以调整便签顺序" : "搜索期间无法排序"
        }
    }
    private var mouseDownLocation: NSPoint?
    private(set) var isDragging = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "circle.grid.2x2.fill", accessibilityDescription: "拖动排序")
        icon.contentTintColor = Theme.textSecondary
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 14),
            icon.heightAnchor.constraint(equalToConstant: 14),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("拖动排序")
        toolTip = "拖动以调整便签顺序"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = isEnabled ? event.locationInWindow : nil
    }

    override func mouseUp(with event: NSEvent) { mouseDownLocation = nil }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, !isDragging, let start = mouseDownLocation,
              hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 5,
              let card, card.owner?.canReorder == true else { return }
        let item = NSPasteboardItem()
        item.setString(card.noteID, forType: Self.pasteboardType)
        let draggingItem = NSDraggingItem(pasteboardWriter: item)
        let image: NSImage
        if let bitmap = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
            card.cacheDisplay(in: card.bounds, to: bitmap)
            image = NSImage(size: card.bounds.size)
            image.addRepresentation(bitmap)
        } else {
            image = NSImage(systemSymbolName: "note.text", accessibilityDescription: nil) ?? NSImage(size: bounds.size)
        }
        draggingItem.setDraggingFrame(convert(card.bounds, from: card), contents: image)
        isDragging = true
        mouseDownLocation = nil
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        mouseDownLocation = nil
        card?.owner?.endNoteDrag()
    }
}

private final class NoteDropIndicator: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// NSView supplies NSDraggingDestination; only this note list registers our private type.
private final class NoteListView: CardListView {
    weak var owner: NotesView?
    private let indicator = NoteDropIndicator()
    private var dragLocation: NSPoint?
    private weak var draggingCard: NoteCardView?
    private var scrollTimer: Timer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupDropDestination()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupDropDestination()
    }

    deinit {
        MainActor.assumeIsolated { scrollTimer?.invalidate() }
    }

    private func setupDropDestination() {
        registerForDraggedTypes([NoteDragGrip.pasteboardType])
        indicator.wantsLayer = true
        indicator.layer?.setThemeBackground(Theme.accent)
        indicator.layer?.cornerRadius = 1
        indicator.isHidden = true
        addSubview(indicator)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let card = owner?.validatedDragCard(sender) else {
            clearDrag()
            return []
        }
        draggingCard = card
        dragLocation = sender.draggingLocation
        updateIndicator()
        if scrollTimer == nil {
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollDuringDrag() }
            }
            scrollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        return .move
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    override func draggingExited(_ sender: NSDraggingInfo?) { clearDrag() }
    override func draggingEnded(_ sender: NSDraggingInfo) { clearDrag() }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) { clearDrag() }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        owner?.validatedDragCard(sender) != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearDrag() }
        guard let owner, let card = owner.validatedDragCard(sender) else { return false }
        draggingCard = card
        dragLocation = sender.draggingLocation
        let target = insertionTarget()
        return owner.moveNote(id: card.noteID, beforeID: target?.noteID)
    }

    private func insertionTarget() -> NoteCardView? {
        guard let owner, let card = draggingCard, let location = dragLocation else { return nil }
        layoutSubtreeIfNeeded()
        let point = stackView.convert(location, from: nil)
        return owner.cardsExcept(card).first { point.y < $0.frame.midY }
    }

    private func updateIndicator() {
        guard let owner, let card = draggingCard else { return }
        let others = owner.cardsExcept(card)
        let target = insertionTarget()
        let y = target.map { $0.frame.minY - 4 } ?? others.last.map { $0.frame.maxY + 4 } ?? 6
        let point = convert(NSPoint(x: 2, y: y), from: stackView)
        let visible = convert(scrollView.contentView.bounds, from: scrollView.contentView)
        indicator.frame = NSRect(x: 2, y: point.y - 1, width: max(0, bounds.width - 4), height: 2)
        indicator.isHidden = !visible.intersects(indicator.frame)
    }

    private func scrollDuringDrag() {
        guard !isHiddenOrHasHiddenAncestor, owner?.canReorder == true,
              let location = dragLocation, draggingCard != nil else {
            clearDrag()
            return
        }
        let point = stackView.convert(location, from: nil)
        let visible = scrollView.documentVisibleRect
        let delta: CGFloat = point.y < visible.minY + 28 ? -12 : (point.y > visible.maxY - 28 ? 12 : 0)
        if delta != 0 {
            let y = min(max(0, visible.minY + delta), max(0, stackView.bounds.height - visible.height))
            scrollView.contentView.scroll(to: NSPoint(x: visible.minX, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        updateIndicator()
    }

    func clearDrag() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        dragLocation = nil
        draggingCard = nil
        indicator.isHidden = true
    }
}

// MARK: - 便签视图

class NotesView: NSView {

    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?
    var onEditingChanged: (() -> Void)?
    var isEditing: Bool { !editorContainer.isHidden }

    private lazy var listView = NoteListView()
    private var noteCards: [NoteCardView] = []
    var onDeleteStateChange: (() -> Void)?
    private weak var pendingDelete: NoteCardView?
    var hasPendingDelete: Bool { pendingDelete != nil }

    fileprivate func resetPendingDelete(_ card: NoteCardView) {
        guard pendingDelete === card else { return }
        pendingDelete = nil
        onDeleteStateChange?()
    }
    private var searchQuery = ""
    private(set) var editingNoteID: String?
    private var originalDraft = ""
    private let editorContainer = NSView()
    private let editorTextView = NoteEditorTextView()
    private let editorStatus = NSTextField(labelWithString: "编辑便签 · ⌘Return 保存")
    private let emptyLabel = NSTextField(labelWithString: "")
    private lazy var emptyAction = NSButton(title: "新建便签", target: self, action: #selector(emptyActionClicked))
    private lazy var listTop = listView.topAnchor.constraint(equalTo: topAnchor)
    private lazy var listBelowEditor = listView.topAnchor.constraint(equalTo: editorContainer.bottomAnchor, constant: 10)
    var onClearSearch: (() -> Void)?
    private var isAddingNote = false

    var orderedNoteIDs: [String] { noteCards.map { $0.noteID } }
    var draftText: String {
        get { editorTextView.string }
        set {
            editorTextView.string = newValue
            let length = (newValue as NSString).length
            if length > 0, let paragraphStyle = editorTextView.defaultParagraphStyle {
                editorTextView.textStorage?.addAttribute(
                    .paragraphStyle,
                    value: paragraphStyle,
                    range: NSRange(location: 0, length: length)
                )
            }
        }
    }
    var hasUnsavedEdits: Bool {
        if isAddingNote {
            return !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return editingNoteID != nil && draftText != originalDraft
    }
    var preferredInputResponder: NSResponder { editorTextView }

    fileprivate lazy var addNoteButton: NSButton = {
        let button = NSButton(title: "＋ 新建", target: self, action: #selector(showInput))
        Theme.styleToolbarButton(button)
        button.font = .systemFont(ofSize: 14, weight: .semibold)
        button.contentTintColor = Theme.onAccent
        button.layer?.setThemeBackground(Theme.accent)
        button.layer?.cornerRadius = 17
        button.layer?.borderWidth = 0.75
        button.layer?.setThemeBorder(Theme.rim)
        button.toolTip = "新增便签"
        button.setAccessibilityLabel("新增便签")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    func showInputForExternalFocus() {
        showInput()
    }

    var count: Int { noteCards.count }
    var visibleCount: Int { noteCards.lazy.filter { !$0.isHidden }.count }
    var saveColor: (String, String) -> Bool = { RustCore.shared.setNoteColor(id: $0, color: $1) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        setupEditor()
        addSubview(editorContainer)
        addSubview(listView)
        listView.translatesAutoresizingMaskIntoConstraints = false
        listView.owner = self
        emptyLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyLabel.textColor = Theme.textPrimary
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)
        Theme.styleEmptyAction(emptyAction)
        emptyAction.imagePosition = .imageLeading
        emptyAction.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyAction)
        NSLayoutConstraint.activate([
            editorContainer.topAnchor.constraint(equalTo: topAnchor),
            editorContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            editorContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            emptyLabel.centerXAnchor.constraint(equalTo: listView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: listView.centerYAnchor, constant: -18),
            emptyAction.centerXAnchor.constraint(equalTo: listView.centerXAnchor),
            emptyAction.topAnchor.constraint(equalTo: emptyLabel.bottomAnchor, constant: 9),
            listTop,
            listView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
            listView.leadingAnchor.constraint(equalTo: leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: trailingAnchor),
            listView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @objc private func emptyActionClicked() {
        if searchQuery.isEmpty { showInput() }
        else { onClearSearch?() }
    }

    private func setEditorVisible(_ visible: Bool) {
        editorContainer.isHidden = !visible
        (visible ? listTop : listBelowEditor).isActive = false
        (visible ? listBelowEditor : listTop).isActive = true
        refreshListHint()
        onEditingChanged?()
        if visible { Theme.reveal(editorContainer) }
        layoutSubtreeIfNeeded()
    }

    private func setupEditor() {
        editorContainer.translatesAutoresizingMaskIntoConstraints = false
        Theme.styleCard(editorContainer, border: Theme.accent)
        editorContainer.isHidden = true

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        editorTextView.isRichText = false
        editorTextView.allowsUndo = true
        editorTextView.isAutomaticQuoteSubstitutionEnabled = false
        editorTextView.isAutomaticDashSubstitutionEnabled = false
        editorTextView.isAutomaticTextReplacementEnabled = false
        editorTextView.isHorizontallyResizable = false
        editorTextView.isVerticallyResizable = true
        editorTextView.autoresizingMask = [.width]
        editorTextView.textContainer?.widthTracksTextView = true
        editorTextView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editorTextView.minSize = .zero
        editorTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let editorFont = NSFont.systemFont(ofSize: 15)
        let editorParagraphStyle = NSMutableParagraphStyle()
        editorParagraphStyle.lineSpacing = 3
        editorParagraphStyle.lineBreakMode = .byWordWrapping
        editorTextView.font = editorFont
        editorTextView.defaultParagraphStyle = editorParagraphStyle
        editorTextView.typingAttributes = [
            .font: editorFont,
            .foregroundColor: Theme.textPrimary,
            .paragraphStyle: editorParagraphStyle,
        ]
        editorTextView.textContainer?.lineBreakMode = .byWordWrapping
        editorTextView.textColor = Theme.textPrimary
        editorTextView.drawsBackground = false
        editorTextView.textContainerInset = NSSize(width: 4, height: 6)
        editorTextView.setAccessibilityLabel("便签正文，多行编辑")
        editorTextView.onSave = { [weak self] in self?.saveEditing() }
        scroll.documentView = editorTextView

        let save = NSButton(title: "保存", target: self, action: #selector(saveClicked))
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelEditing))
        save.bezelStyle = .rounded
        save.bezelColor = Theme.accent
        cancel.bezelStyle = .rounded
        cancel.contentTintColor = Theme.textSecondary
        save.toolTip = "保存便签（⌘Return）"
        editorStatus.font = .systemFont(ofSize: 11)
        editorStatus.textColor = Theme.textSecondary
        editorStatus.cell?.wraps = true
        editorStatus.maximumNumberOfLines = 2
        editorStatus.lineBreakMode = .byWordWrapping
        editorStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: [editorStatus, cancel, save])
        actions.spacing = 6
        actions.translatesAutoresizingMaskIntoConstraints = false
        editorContainer.addSubview(scroll)
        editorContainer.addSubview(actions)
        let preferredHeight = editorContainer.heightAnchor.constraint(equalToConstant: 164)
        preferredHeight.priority = .fittingSizeCompression
        NSLayoutConstraint.activate([
            preferredHeight,
            scroll.topAnchor.constraint(equalTo: editorContainer.topAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: editorContainer.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: editorContainer.trailingAnchor, constant: -6),
            scroll.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -4),
            actions.leadingAnchor.constraint(equalTo: editorContainer.leadingAnchor, constant: 8),
            actions.trailingAnchor.constraint(equalTo: editorContainer.trailingAnchor, constant: -8),
            actions.bottomAnchor.constraint(equalTo: editorContainer.bottomAnchor, constant: -6),
        ])
    }

    @discardableResult
    func beginEditing(id: String) -> Bool {
        guard let card = noteCards.first(where: { $0.noteID == id }) else { return false }
        if editingNoteID == id {
            window?.makeFirstResponder(editorTextView)
            return true
        }
        guard !hasUnsavedEdits else {
            reportEditorError("请先保存或取消当前编辑，再编辑其他便签")
            window?.makeFirstResponder(editorTextView)
            return false
        }
        editingNoteID = id
        isAddingNote = false
        originalDraft = card.body
        draftText = originalDraft
        editorTextView.undoManager?.removeAllActions()
        editorTextView.setSelectedRange(NSRange(location: 0, length: 0))
        editorTextView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        editorStatus.stringValue = "编辑便签 · ⌘Return 保存"
        editorStatus.toolTip = editorStatus.stringValue
        setEditorVisible(true)
        window?.makeFirstResponder(editorTextView)
        return true
    }

    @discardableResult
    func saveEditing() -> Bool {
        guard isEditing, !editorTextView.hasMarkedText() else { return false }
        let content = draftText
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reportEditorError(isAddingNote ? "内容不能为空，请继续编辑或取消" : "内容不能为空；原便签未更改，请修改或取消")
            return false
        }

        if isAddingNote {
            guard let id = RustCore.shared.createNote(body: content) else {
                reportEditorError("保存失败，草稿已保留，请重试")
                return false
            }
            let note = NoteItem(id: id, title: "", body: content, color: "yellow")
            finishEditing()
            if !searchQuery.isEmpty { onClearSearch?() }
            addNoteCard(note, atTop: true)
            listView.layoutSubtreeIfNeeded()
            listView.scrollView.contentView.scroll(to: .zero)
            listView.scrollView.reflectScrolledClipView(listView.scrollView.contentView)
            onChange?()
            return true
        }

        guard let id = editingNoteID,
              let card = noteCards.first(where: { $0.noteID == id }) else { return false }
        guard RustCore.shared.saveNote(id: id, content: content) else {
            reportEditorError("保存失败，草稿已保留，请重试")
            return false
        }
        card.updateContent(content)
        finishEditing()
        filter(query: searchQuery)
        onChange?()
        return true
    }

    private func reportEditorError(_ message: String) {
        editorStatus.stringValue = message
        editorStatus.toolTip = message
        onError?(message)
    }

    @objc private func saveClicked() { saveEditing() }

    @objc func cancelEditing() { finishEditing() }

    private func finishEditing() {
        window?.makeFirstResponder(nil)
        editingNoteID = nil
        isAddingNote = false
        originalDraft = ""
        draftText = ""
        editorTextView.undoManager?.removeAllActions()
        setEditorVisible(false)
    }

    @objc private func showInput() {
        if editingNoteID != nil {
            guard !hasUnsavedEdits else {
                reportEditorError("请先保存或取消当前编辑，再新建便签")
                return
            }
            finishEditing()
        }
        if isAddingNote {
            window?.makeFirstResponder(editorTextView)
            return
        }
        isAddingNote = true
        originalDraft = ""
        draftText = ""
        editorTextView.undoManager?.removeAllActions()
        editorTextView.setSelectedRange(NSRange(location: 0, length: 0))
        editorStatus.stringValue = "新建便签 · ⌘Return 保存"
        editorStatus.toolTip = editorStatus.stringValue
        setEditorVisible(true)
        window?.makeFirstResponder(editorTextView)
    }

    func loadCards(_ notes: [NoteItem]) {
        for note in notes { insertCard(note, atTop: false) }
    }

    func addNoteCard(_ note: NoteItem, atTop: Bool = false) {
        insertCard(note, atTop: atTop)
        filter(query: searchQuery)
    }

    private func insertCard(_ note: NoteItem, atTop: Bool) {
        let card = NoteCardView()
        let id = note.id
        card.configure(note)
        card.owner = self
        card.onDelete = { [weak self, weak card] in
            guard let self = self, let card = card else { return }
            self.confirmDelete(card, id: id)
        }
        card.onEdit = { [weak self] in self?.beginEditing(id: id) }
        card.translatesAutoresizingMaskIntoConstraints = false
        if atTop { noteCards.insert(card, at: 0) } else { noteCards.append(card) }
        listView.addCard(card, atTop: atTop)
        if atTop { Theme.reveal(card) }
    }

    private func confirmDelete(_ card: NoteCardView, id: String) {
        guard editingNoteID != id else {
            reportEditorError("请先保存或取消此便签的编辑，再删除")
            return
        }
        guard window != nil else { return }
        if card.consumeDeleteConfirmation() {
            removeCard(card, id: id)
        } else {
            pendingDelete?.cancelDeleteConfirmation()
            card.armDeleteConfirmation()
            pendingDelete = card
            onDeleteStateChange?()
        }
    }

    private func removeCard(_ card: NoteCardView, id: String) {
        // Never delete the original out from under an open draft, even a clean one.
        guard editingNoteID != id else {
            reportEditorError("请先保存或取消此便签的编辑，再删除")
            return
        }
        guard RustCore.shared.deleteNote(id: id) else {
            onError?("删除失败，请重试")
            return
        }
        noteCards.removeAll { $0 === card }
        listView.stackView.removeArrangedSubview(card)
        card.removeFromSuperview()
        updateOrderingControls()
        onChange?()
    }

    var canReorder: Bool { searchQuery.isEmpty }

    /// Move one step using the same persistence-first path as drag and drop.
    @discardableResult
    func moveNote(id: String, offset: Int) -> Bool {
        guard canReorder, offset == -1 || offset == 1,
              let index = noteCards.firstIndex(where: { $0.noteID == id }),
              noteCards.indices.contains(index + offset) else { return false }
        let beforeID = offset < 0 ? noteCards[index - 1].noteID
            : (index + 2 < noteCards.count ? noteCards[index + 2].noteID : nil)
        return moveNote(id: id, beforeID: beforeID)
    }

    @discardableResult
    func moveNote(id: String, beforeID: String?) -> Bool {
        guard canReorder, let source = noteCards.firstIndex(where: { $0.noteID == id }) else { return false }
        if beforeID == id { return true }
        if let beforeID, !noteCards.contains(where: { $0.noteID == beforeID }) { return false }
        let card = noteCards[source]
        var reordered = noteCards.filter { $0 !== card }
        let destination = beforeID.flatMap { target in reordered.firstIndex { $0.noteID == target } } ?? reordered.count
        if destination == source { return true }
        guard RustCore.shared.moveNote(id: id, beforeID: beforeID) else {
            onError?("排序保存失败，原顺序已保留，请重试")
            return false
        }
        reordered.insert(card, at: destination)
        noteCards = reordered
        // 保留卡片实例及宽度约束，只调整排列顺序。
        listView.stackView.removeArrangedSubview(card)
        listView.stackView.insertArrangedSubview(card, at: destination)
        updateOrderingControls()
        onChange?()
        return true
    }

    fileprivate func validatedDragCard(_ info: NSDraggingInfo) -> NoteCardView? {
        guard canReorder, !isHiddenOrHasHiddenAncestor,
              info.draggingSourceOperationMask.contains(.move),
              let grip = info.draggingSource as? NoteDragGrip,
              let card = grip.card, card.owner === self,
              card.dragGrip === grip, grip.isDragging,
              noteCards.contains(where: { $0 === card }),
              info.draggingPasteboard.string(forType: NoteDragGrip.pasteboardType) == card.noteID else { return nil }
        return card
    }

    fileprivate func cardsExcept(_ card: NoteCardView) -> [NoteCardView] {
        noteCards.filter { $0 !== card }
    }

    fileprivate func endNoteDrag() { listView.clearDrag() }

    private func refreshListHint() {
        let hidden = isEditing || noteCards.contains { !$0.isHidden }
        emptyLabel.isHidden = hidden
        emptyAction.isHidden = hidden
        guard !hidden else { return }
        emptyLabel.stringValue = searchQuery.isEmpty ? "记下此刻的想法" : "没有匹配的便签"
        emptyAction.title = searchQuery.isEmpty ? "新建便签" : "清空搜索"
        emptyAction.image = NSImage(systemSymbolName: searchQuery.isEmpty ? "square.and.pencil" : "xmark.circle",
                                    accessibilityDescription: nil)
    }

    private func updateOrderingControls() {
        refreshListHint()
        for card in noteCards {
            card.setOrderingEnabled(canReorder)
        }
        if !canReorder { listView.clearDrag() }
    }

    func filter(query: String) {
        searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for card in noteCards {
            card.isHidden = !searchQuery.isEmpty && !card.matches(query: searchQuery)
        }
        updateOrderingControls()
    }

    func clear() {
        guard editingNoteID == nil && !isAddingNote else {
            reportEditorError("请先保存或取消当前编辑，再清空列表")
            return
        }
        listView.clearDrag()
        noteCards.forEach {
            listView.stackView.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        noteCards.removeAll()
        updateOrderingControls()
        onChange?()
    }
}

// MARK: - 便签卡片

/// Give each icon its own hover target even when the whole card is highlighted.
private final class CardActionButton: NSButton {
    var destructive = false
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        wantsLayer = true
        layer?.cornerRadius = Theme.controlRadius
        let color = destructive ? NSColor.systemRed : Theme.accent
        layer?.setThemeBackground(color.withAlphaComponent(0.13), animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        layer?.setThemeBackground(.clear, animated: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { layer?.setThemeBackground(.clear) }
    }
}

/// Note bodies use the list's single scrolling surface, including over selected text.
private final class NoteBodyTextView: NSTextView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

class NoteCardView: NSView {

    var onDelete: (() -> Void)?
    var onEdit: (() -> Void)?
    fileprivate weak var owner: NotesView?
    private(set) var noteID = ""
    private var title = ""
    private var content = ""
    var body: String { content }
    fileprivate let dragGrip = NoteDragGrip()
    private(set) var noteColor = ""
    private let bodyTextView = NoteBodyTextView()
    private var bodyHeight: NSLayoutConstraint!
    private var paperColor = Theme.glassCard
    private var hoverColor = Theme.glassHover

    private lazy var colorButton = actionButton("paintpalette", label: "便签颜色", action: #selector(showColors))
    private lazy var copyNoteButton = actionButton("doc.on.doc", label: "复制全文", action: #selector(copyNote))
    private lazy var editButton = actionButton("square.and.pencil", label: "编辑便签", action: #selector(editClicked))
    private lazy var deleteButton = actionButton("trash", label: "删除便签", action: #selector(deleteClicked))

    private func actionButton(_ symbol: String, label: String, action: Selector) -> CardActionButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = CardActionButton(image: image, target: self, action: action)
        Theme.styleToolbarButton(button)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }

    private var deleteDeadline: TimeInterval?
    private var deleteResetWork: DispatchWorkItem?
    private var deleteEventMonitor: Any?
    private var deleteFocusObserver: NSObjectProtocol?

    fileprivate func armDeleteConfirmation() {
        cancelDeleteConfirmation()
        deleteDeadline = ProcessInfo.processInfo.systemUptime + 3
        deleteButton.image = NSImage(systemSymbolName: "trash.fill", accessibilityDescription: nil)
        deleteButton.contentTintColor = .systemRed
        deleteButton.toolTip = "再次点击确认删除便签（3 秒内有效）"
        deleteButton.setAccessibilityLabel("再次点击确认删除便签")
        window?.makeFirstResponder(deleteButton)
        let reset = DispatchWorkItem { [weak self] in self?.cancelDeleteConfirmation() }
        deleteResetWork = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: reset)
        deleteEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            let isDeleteClick = event.type == .leftMouseDown && event.window === self.window
                && self.deleteButton.bounds.contains(self.deleteButton.convert(event.locationInWindow, from: nil))
            let isKeyboardActivation = event.type == .keyDown && event.keyCode == 49
                && self.window?.firstResponder === self.deleteButton
            if !isDeleteClick && !isKeyboardActivation { self.cancelDeleteConfirmation() }
            return event
        }
        deleteFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelDeleteConfirmation() }
        }
    }

    fileprivate func consumeDeleteConfirmation() -> Bool {
        let confirmed = deleteDeadline.map { ProcessInfo.processInfo.systemUptime < $0 } ?? false
        cancelDeleteConfirmation()
        return confirmed
    }

    fileprivate func cancelDeleteConfirmation() {
        deleteDeadline = nil
        deleteResetWork?.cancel()
        deleteResetWork = nil
        if let monitor = deleteEventMonitor { NSEvent.removeMonitor(monitor) }
        deleteEventMonitor = nil
        if let observer = deleteFocusObserver { NotificationCenter.default.removeObserver(observer) }
        deleteFocusObserver = nil
        owner?.resetPendingDelete(self)
        deleteButton.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        deleteButton.contentTintColor = Theme.textSecondary
        deleteButton.toolTip = "删除便签"
        deleteButton.setAccessibilityLabel("删除便签")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        cancelDeleteConfirmation()
    }

    isolated deinit {
        deleteResetWork?.cancel()
        if let monitor = deleteEventMonitor { NSEvent.removeMonitor(monitor) }
        if let observer = deleteFocusObserver { NotificationCenter.default.removeObserver(observer) }
    }

    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        Theme.styleCard(self)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        bodyTextView.translatesAutoresizingMaskIntoConstraints = false
        bodyTextView.isEditable = false
        bodyTextView.isSelectable = true
        bodyTextView.isRichText = false
        bodyTextView.drawsBackground = false
        bodyTextView.textContainerInset = NSSize(width: 0, height: 2)
        bodyTextView.textContainer?.lineFragmentPadding = 0
        bodyTextView.isHorizontallyResizable = false
        bodyTextView.isVerticallyResizable = false
        bodyTextView.minSize = .zero
        bodyTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        bodyTextView.textContainer?.widthTracksTextView = true
        bodyTextView.textContainer?.containerSize = NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude)
        bodyTextView.setAccessibilityLabel("便签完整正文")
        bodyTextView.setAccessibilityHelp("随列表滚动阅读，使用底部按钮复制全文或编辑")
        addSubview(bodyTextView)
        bodyHeight = bodyTextView.heightAnchor.constraint(equalToConstant: 24)
        bodyHeight.isActive = true
        dragGrip.card = self
        dragGrip.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.destructive = true
        for button in [dragGrip, colorButton, copyNoteButton, editButton, deleteButton] {
            addSubview(button)
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 30),
                button.heightAnchor.constraint(equalToConstant: 30),
                button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            ])
        }
        NSLayoutConstraint.activate([
            bodyTextView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            bodyTextView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.pageInset),
            bodyTextView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.pageInset),
            bodyTextView.bottomAnchor.constraint(equalTo: deleteButton.topAnchor, constant: -5),
            dragGrip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            colorButton.leadingAnchor.constraint(equalTo: dragGrip.trailingAnchor, constant: 4),
            copyNoteButton.trailingAnchor.constraint(equalTo: editButton.leadingAnchor, constant: -4),
            editButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    override func layout() {
        super.layout()
        let width = bodyTextView.bounds.width
        guard width > 0, let container = bodyTextView.textContainer,
              let manager = bodyTextView.layoutManager else { return }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        manager.ensureLayout(for: container)
        let textHeight = ceil(max(manager.usedRect(for: container).maxY, manager.extraLineFragmentRect.maxY)) + 4
        let visibleHeight = max(24, textHeight)
        if abs(bodyHeight.constant - visibleHeight) > 0.5 {
            bodyHeight.constant = visibleHeight
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.setThemeSurface(hoverColor, animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        layer?.setThemeSurface(paperColor, animated: true)
    }

    func configure(_ note: NoteItem) {
        noteID = note.id
        title = note.title
        content = note.body
        refreshText()
        cancelDeleteConfirmation()
        applyColor(note.color)
    }

    @objc private func showColors() {
        let panel = window as? NotchPanel
        panel?.trackingNoteMenu = true
        defer { panel?.trackingNoteMenu = false }
        let edge = colorButton.isFlipped ? colorButton.bounds.maxY : colorButton.bounds.minY
        makeColorMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: edge), in: colorButton)
    }

    func makeColorMenu() -> NSMenu {
        let menu = NSMenu(title: "便签颜色")
        for (key, title, tint) in Theme.noteColors {
            let item = NSMenuItem(title: title, action: #selector(selectColor(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = key
            item.state = key == noteColor ? .on : .off
            item.image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                tint.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                return true
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func selectColor(_ item: NSMenuItem) {
        if let key = item.representedObject as? String { changeColor(key) }
    }

    func changeColor(_ key: String) {
        guard key != noteColor, let owner else { return }
        guard owner.saveColor(noteID, key) else {
            owner.onError?("颜色保存失败，已保留原色")
            return
        }
        applyColor(key, animated: true)
    }

    private func applyColor(_ key: String, animated: Bool = false) {
        noteColor = key
        let paper = Theme.noteColors.first { $0.key == key }
        let title = paper?.title ?? "默认"
        colorButton.toolTip = "便签颜色 · " + title
        colorButton.setAccessibilityValue(title)
        let tint = paper?.tint ?? Theme.accent
        paperColor = Theme.paper(tint: tint)
        hoverColor = Theme.paper(tint: tint, hovered: true)
        layer?.setThemeSurface(paperColor, animated: animated)
    }

    func updateContent(_ content: String) {
        self.content = content
        // Match Rust's body.lines().next().chars().take(50), without changing the body.
        title = String(content.unicodeScalars.prefix(50).prefix { $0 != "\n" && $0 != "\r" })
        refreshText()
    }

    private func refreshText() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let text = NSMutableAttributedString(string: content.isEmpty ? "空白便签" : content, attributes: [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: Theme.textPrimary,
            .paragraphStyle: paragraph,
        ])
        // Only style a short, separate opening line. Keep the original selectable string intact.
        let firstBreak = (content as NSString).rangeOfCharacter(from: .newlines).location
        if (1...50).contains(firstBreak) {
            let heading = paragraph.mutableCopy() as! NSMutableParagraphStyle
            heading.paragraphSpacing = 6
            text.addAttributes([.font: NSFont.systemFont(ofSize: 17, weight: .semibold),
                                .paragraphStyle: heading], range: NSRange(location: 0, length: firstBreak))
        }
        bodyTextView.textStorage?.setAttributedString(text)
        needsLayout = true
    }

    func setOrderingEnabled(_ enabled: Bool) {
        dragGrip.isEnabled = enabled
        window?.invalidateCursorRects(for: dragGrip)
    }

    @objc private func editClicked() { onEdit?() }

    @objc private func copyNote() {
        guard ClipboardMonitor.write(content: content, kind: "text") else {
            owner?.onError?("复制失败，请重试")
            NSSound.beep()
            return
        }
        copyNoteButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制全文")
        copyNoteButton.contentTintColor = Theme.accent
        Theme.reveal(copyNoteButton)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            copyNoteButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            copyNoteButton.contentTintColor = Theme.textSecondary
        }
    }

    func matches(query: String) -> Bool {
        return title.lowercased().contains(query) || content.lowercased().contains(query)
    }

    @objc private func deleteClicked() {
        onDelete?()
    }
}

// MARK: - 剪贴板视图

class ClipboardView: NSView {

    var onChange: (() -> Void)?

    private lazy var listView = ClipboardListView()
    private var items: [HistoryItem] = []
    // Load each scope once; mutations update or invalidate both snapshots.
    private var scopeCache: [Bool: [HistoryItem]] = [:]
    private(set) var count = 0
    private var query = ""
    private var favoritesOnly = false
    private var historySearch: (Bool) -> [HistoryItem]? = RustCore.sharedHistory
    private var saveFavorite: (String, Bool) -> Bool = {
        RustCore.shared.setHistoryFavorite(id: $0, favorite: $1)
    }
    fileprivate lazy var scopeControl: NSSegmentedControl = {
        let control = PanelNavigation(labels: ["全部", "收藏"], trackingMode: .selectOne,
                                         target: self, action: #selector(scopeChanged))
        control.selectedSegment = 0
        Theme.styleNavigation(control)
        control.setAccessibilityLabel("剪贴板列表范围")
        control.toolTip = "收藏后移入收藏列表；取消收藏回到全部，清理历史时保留收藏"
        control.identifier = NSUserInterfaceItemIdentifier("clipboard-scope")
        control.translatesAutoresizingMaskIntoConstraints = false
        return control
    }()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private lazy var emptyAction = NSButton(title: "重新加载", target: self, action: #selector(emptyActionClicked))
    private var readFailed = false
    var onClearSearch: (() -> Void)?

    var isShowingFavorites: Bool { favoritesOnly }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    init(loadHistoryOnStart: Bool, toolbar: NSStackView? = nil,
         historySearch: @escaping (Bool) -> [HistoryItem]? = RustCore.sharedHistory,
         saveFavorite: @escaping (String, Bool) -> Bool = {
             RustCore.shared.setHistoryFavorite(id: $0, favorite: $1)
         }) {
        super.init(frame: .zero)
        self.historySearch = historySearch
        self.saveFavorite = saveFavorite
        setupUI(loadHistoryOnStart: loadHistoryOnStart, toolbar: toolbar)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI(loadHistoryOnStart: Bool = true, toolbar: NSStackView? = nil) {
        addSubview(listView)
        if let toolbar {
            toolbar.addArrangedSubview(scopeControl)
            listView.topAnchor.constraint(equalTo: topAnchor).isActive = true
        } else {
            addSubview(scopeControl)
            NSLayoutConstraint.activate([
                scopeControl.topAnchor.constraint(equalTo: topAnchor, constant: 4),
                scopeControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                listView.topAnchor.constraint(equalTo: scopeControl.bottomAnchor, constant: 6),
            ])
        }
        emptyLabel.alignment = .center
        emptyLabel.font = .systemFont(ofSize: 14, weight: .medium)
        emptyLabel.textColor = Theme.textSecondary
        Theme.styleEmptyAction(emptyAction)
        let prompt = NSStackView(views: [emptyLabel, emptyAction])
        prompt.orientation = .vertical
        prompt.alignment = .centerX
        prompt.spacing = 8
        prompt.translatesAutoresizingMaskIntoConstraints = false
        addSubview(prompt)
        listView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scopeControl.heightAnchor.constraint(equalToConstant: 30),
            listView.leadingAnchor.constraint(equalTo: leadingAnchor),
            listView.trailingAnchor.constraint(equalTo: trailingAnchor),
            listView.bottomAnchor.constraint(equalTo: bottomAnchor),
            prompt.centerYAnchor.constraint(equalTo: listView.centerYAnchor),
            prompt.centerXAnchor.constraint(equalTo: listView.centerXAnchor),
            prompt.widthAnchor.constraint(lessThanOrEqualTo: listView.widthAnchor, constant: -24),
        ])
        listView.onFocusRemoved = { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.scopeControl)
        }
        listView.onFavorite = { [weak self] id in self?.toggleFavorite(id: id) }
        listView.onDelete = { id in
            guard RustCore.shared.deleteHistoryEntry(id: id) else { NSSound.beep(); return }
            NotificationCenter.default.post(name: .clipboardHistoryDeleted, object: nil, userInfo: ["id": id])
        }
        NotificationCenter.default.addObserver(self, selector: #selector(historyDeleted(_:)), name: .clipboardHistoryDeleted, object: nil)
        if loadHistoryOnStart { reloadHistory() }
        else { applyFilter() }
    }

    @objc private func emptyActionClicked() {
        if readFailed { reloadHistory() }
        else { onClearSearch?() }
    }

    @discardableResult
    func reloadHistory() -> Bool {
        // Invalidate even on failure: a capture/trim may already have changed storage.
        scopeCache.removeAll()
        guard let loaded = historySearch(favoritesOnly) else {
            if items.isEmpty {
                readFailed = true
                applyFilter()
            }
            return false
        }
        readFailed = false
        items = loaded
        scopeCache[favoritesOnly] = loaded
        applyFilter()
        return true
    }

    @objc private func scopeChanged() {
        let next = scopeControl.selectedSegment == 1
        guard next != favoritesOnly else { return }
        guard let loaded = scopeCache[next] ?? historySearch(next) else {
            scopeControl.selectedSegment = favoritesOnly ? 1 : 0
            NSSound.beep()
            return
        }
        favoritesOnly = next
        readFailed = false
        items = loaded
        scopeCache[next] = loaded
        applyFilter(resetScroll: true)
        Theme.reveal(listView)
    }

    private func toggleFavorite(id: String) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items[index]
        item.isFavorite.toggle()
        guard saveFavorite(id, item.isFavorite) else { NSSound.beep(); return }
        listView.updateVisibleItem(item)
        items.remove(at: index)
        scopeCache[favoritesOnly] = items
        if var destination = scopeCache[item.isFavorite] {
            destination.removeAll { $0.id == id }
            destination.append(item)
            destination.sort { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp > $1.timestamp }
            scopeCache[item.isFavorite] = Array(destination.prefix(5000))
        }
        applyFilter()
        NotificationCenter.default.post(name: .clipboardFavoritesChanged, object: nil)
    }

    @objc private func historyDeleted(_ notification: Notification) {
        guard let id = notification.userInfo?["id"] as? String else { return }
        for scope in [false, true] {
            scopeCache[scope]?.removeAll { $0.id == id }
        }
        items.removeAll { $0.id == id }
        applyFilter()
    }

    func addItem(_ item: HistoryItem, refresh: Bool = true) {
        for scope in [false, true] {
            scopeCache[scope]?.removeAll { $0.id == item.id || ($0.kind == item.kind && $0.content == item.content) }
        }
        items.removeAll { $0.id == item.id || ($0.kind == item.kind && $0.content == item.content) }
        if item.isFavorite == favoritesOnly {
            readFailed = false
            items.insert(item, at: 0)
            items = Array(items.prefix(5000))
            scopeCache[favoritesOnly] = items
        } else if scopeCache[item.isFavorite] != nil {
            scopeCache[item.isFavorite]?.insert(item, at: 0)
            scopeCache[item.isFavorite] = scopeCache[item.isFavorite].map { Array($0.prefix(5000)) }
        }
        if refresh { applyFilter() }
    }

    func filter(query: String) {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard self.query != normalized else { return }
        self.query = normalized
        applyFilter(resetScroll: true)
    }

    private func applyFilter(resetScroll: Bool = false) {
        let visible = query.isEmpty ? items : items.filter {
            $0.preview.range(of: query, options: .caseInsensitive) != nil ||
                ($0.kind == "text" && $0.content.range(of: query, options: .caseInsensitive) != nil)
        }
        count = visible.count
        listView.show(visible, resetScroll: resetScroll)
        emptyLabel.isHidden = count > 0
        emptyAction.isHidden = count > 0 || (!readFailed && (query.isEmpty || onClearSearch == nil))
        if count == 0 {
            emptyLabel.stringValue = readFailed ? "剪贴板记录读取失败" : !query.isEmpty ? "没有找到匹配的内容"
                : (favoritesOnly ? "暂无收藏，点击记录旁的星标即可收藏" : "暂无剪贴板记录")
            emptyAction.title = readFailed ? "重新加载" : "清空搜索"
        }
        onChange?()
    }

    func clearHistory() -> Bool {
        guard RustCore.shared.clearHistory() else { return false }
        scopeCache[false] = []
        if !favoritesOnly { items.removeAll() }
        applyFilter()
        return true
    }
}

/// Fixed-height preview rows keep layout and view ownership proportional to the viewport.
/// Full content remains in the model for search/copy; images decode only for visible cards.
private final class ClipboardListView: NSView {
    private final class DocumentView: NSView {
        override var isFlipped: Bool { true }
    }
    private let scrollView = NSScrollView()
    private let document = DocumentView()
    private var items: [HistoryItem] = []
    private var cards: [String: ClipboardCardView] = [:]
    private var reusable: [ClipboardCardView] = []
    private var updating = false
    private let rowStride: CGFloat = 80 + Theme.cardGap
    var onFavorite: ((String) -> Void)?
    var onDelete: ((String) -> Void)?
    var onFocusRemoved: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.documentView = document
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisible),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(updateVisible),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ items: [HistoryItem], resetScroll: Bool) {
        self.items = items
        if resetScroll { scrollView.contentView.scroll(to: .zero) }
        updateVisible()
    }

    func updateVisibleItem(_ item: HistoryItem) {
        cards[item.id]?.configure(with: item)
    }

    override func layout() {
        super.layout()
        updateVisible()
    }

    @objc private func updateVisible() {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let initial = scrollView.contentView.bounds
        let height = max(initial.height, CGFloat(items.count) * rowStride + 12)
        document.setFrameSize(NSSize(width: initial.width, height: height))
        // A non-overlay scroller can take up space as soon as document height changes.
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let viewport = scrollView.contentView.bounds
        if viewport.width != initial.width {
            document.setFrameSize(NSSize(width: viewport.width, height: height))
        }
        let offset = max(0, min(viewport.minY, height - viewport.height))
        if offset != viewport.minY {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        }
        let first = max(0, min(items.count, Int(offset / rowStride) - 2))
        let end = min(items.count, Int(ceil((offset + viewport.height) / rowStride)) + 2)
        var indices = Array(first..<end)
        // Never rebind a focused button to another record during scrolling.
        if let responder = window?.firstResponder as? NSView,
           let focused = cards.first(where: { responder.isDescendant(of: $0.value) }) {
            if let index = items.firstIndex(where: { $0.id == focused.key }) {
                if !indices.contains(index) { indices.append(index) }
            } else {
                onFocusRemoved?()
            }
        }
        let visibleIDs = Set(indices.map { items[$0].id })
        for id in Array(cards.keys) where !visibleIDs.contains(id) {
            let card = cards.removeValue(forKey: id)!
            card.isHidden = true
            card.removeFromSuperview()
            reusable.append(card)
        }
        for index in indices {
            let item = items[index]
            let card: ClipboardCardView
            if let existing = cards[item.id] { card = existing }
            else {
                card = reusable.popLast() ?? ClipboardCardView()
                cards[item.id] = card
                document.addSubview(card)
            }
            card.configure(with: item)
            card.onFavorite = { [weak self, id = item.id] in self?.onFavorite?(id) }
            card.onDelete = { [weak self, id = item.id] in self?.onDelete?(id) }
            card.frame = NSRect(x: 2, y: 6 + CGFloat(index) * rowStride,
                                width: max(0, viewport.width - 4), height: rowStride - Theme.cardGap)
            card.isHidden = false
        }
        // Do not retain invisible image payloads or grow the pool after resizing.
        reusable.removeAll()
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

// MARK: - 剪贴板卡片

/// The container owns the width; text contributes only its wrapped height.
final class ClipboardPreviewLabel: NSTextField {
    override var intrinsicContentSize: NSSize {
        let size = super.intrinsicContentSize
        return NSSize(width: NSView.noIntrinsicMetric, height: size.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 0, preferredMaxLayoutWidth != newSize.width {
            preferredMaxLayoutWidth = newSize.width
            invalidateIntrinsicContentSize()
        }
    }
}

class ClipboardCardView: NSView {

    var onDelete: (() -> Void)?
    var onFavorite: (() -> Void)?
    private lazy var favoriteButton: NSButton = {
        let button = CardActionButton()
        button.setButtonType(.momentaryPushIn)
        button.isBordered = false
        button.target = self
        button.action = #selector(toggleFavorite)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    @objc private func toggleFavorite() { onFavorite?() }
    private lazy var deleteButton: NSButton = {
        let button = CardActionButton(image: NSImage(systemSymbolName: "trash", accessibilityDescription: "删除这条记录") ?? NSImage(), target: self, action: #selector(deleteContent))
        button.isBordered = false
        button.contentTintColor = Theme.textSecondary
        button.destructive = true
        button.toolTip = "删除这条剪贴板记录"
        button.setAccessibilityLabel("删除这条剪贴板记录")
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    @objc private func deleteContent() { onDelete?() }

    private lazy var iconView: NSImageView = {
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        imageView.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "剪贴板")
        imageView.contentTintColor = Theme.textTertiary
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private lazy var previewLabel: NSTextField = {
        let label = ClipboardPreviewLabel(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 14)
        label.textColor = Theme.textPrimary
        label.translatesAutoresizingMaskIntoConstraints = false
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byCharWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }()

    private lazy var timeLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 11)
        label.textColor = Theme.textTertiary
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private lazy var recognizeButton: NSButton = {
        let button = CardActionButton()
        button.image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: "提取文字")
        button.toolTip = "在本机提取图片文字"
        button.setAccessibilityLabel("提取图片文字")
        button.isBordered = false
        button.contentTintColor = Theme.textSecondary
        button.target = self
        button.action = #selector(recognizeImage)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    @objc private func recognizeImage() {
        guard let item, item.kind == "image", let data = Data(base64Encoded: item.content) else { return }
        TextExtractionPanel.open(.data(data))
    }

    private lazy var copyButton: NSButton = {
        let button = CardActionButton()
        button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制")
        button.bezelStyle = .regularSquare
        button.translatesAutoresizingMaskIntoConstraints = false
        button.isBordered = false
        button.contentTintColor = Theme.textSecondary
        button.wantsLayer = true
        button.layer?.cornerRadius = 7
        return button
    }()

    private var item: HistoryItem?
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupUI()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
    }

    private func setupUI() {
        Theme.styleCard(self)
        addSubview(iconView)
        addSubview(previewLabel)
        addSubview(timeLabel)
        addSubview(recognizeButton)
        addSubview(copyButton)
        addSubview(favoriteButton)

        addSubview(deleteButton)

        copyButton.target = self
        copyButton.action = #selector(copyContent)

        for button in [recognizeButton, favoriteButton, copyButton, deleteButton] {
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 30),
                button.heightAnchor.constraint(equalToConstant: 30),
                button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
            ])
        }
        NSLayoutConstraint.activate([
            previewLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            previewLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.pageInset),
            previewLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.pageInset),
            previewLabel.bottomAnchor.constraint(lessThanOrEqualTo: deleteButton.topAnchor),
            iconView.leadingAnchor.constraint(equalTo: previewLabel.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            timeLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: recognizeButton.leadingAnchor, constant: -4),
            recognizeButton.trailingAnchor.constraint(equalTo: favoriteButton.leadingAnchor, constant: -4),
            timeLabel.centerYAnchor.constraint(equalTo: deleteButton.centerYAnchor),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            copyButton.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -4),
            favoriteButton.trailingAnchor.constraint(equalTo: copyButton.leadingAnchor, constant: -4),
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        layer?.setThemeSurface(Theme.glassHover, animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        layer?.setThemeSurface(Theme.glassCard, animated: true)
    }

    func configure(with item: HistoryItem) {
        guard self.item != item else { return }
        if self.item?.id != item.id {
            copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制")
            copyButton.toolTip = "复制完整内容"
            layer?.setThemeSurface(Theme.glassCard)
            copyButton.layer?.setThemeBackground(.clear)
            copyButton.contentTintColor = Theme.textSecondary
        }
        if self.item?.kind != item.kind || self.item?.content != item.content {
            iconView.image = item.kind == "image"
                ? Data(base64Encoded: item.content).flatMap { NSImage(data: $0) }
                : NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "文本")
        }
        self.item = item
        recognizeButton.isHidden = item.kind != "image"
        previewLabel.stringValue = item.preview
        timeLabel.stringValue = (item.isFavorite ? "已收藏 · " : "") + Self.dateFormatter.string(from: item.timestamp)
        favoriteButton.image = NSImage(systemSymbolName: item.isFavorite ? "star.fill" : "star", accessibilityDescription: nil)
        favoriteButton.contentTintColor = item.isFavorite ? Theme.accent : Theme.textSecondary
        favoriteButton.toolTip = item.isFavorite ? "取消收藏" : "收藏，清理历史时保留"
        favoriteButton.setAccessibilityLabel(item.isFavorite ? "取消收藏这条记录" : "收藏这条记录")
        favoriteButton.setAccessibilityValue(item.isFavorite ? "已收藏" : "未收藏")
    }

    @objc private func copyContent() {
        guard let item = item else { return }
        guard ClipboardMonitor.write(content: item.content, kind: item.kind) else {
            copyButton.toolTip = "复制失败，请重试"
            NSSound.beep()
            return
        }
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        copyButton.toolTip = "已复制"
        Theme.reveal(copyButton)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self, id = item.id] in
            guard let self, self.item?.id == id else { return }
            self.copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制")
            self.copyButton.toolTip = "复制完整内容"
        }
    }
}
