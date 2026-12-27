//
//  NotchPanel.swift
//  ClipboardNotes
//
//  刘海面板窗口
//

import AppKit

/// 刘海面板窗口
/// 参考 DESIGN.md 4.2 节：刘海下沿面板
class NotchPanel: NSPanel {
    
    // MARK: - 常量
    
    private var panelWidth: CGFloat { CGFloat(AppSettings.shared.notePanelWidth) }
    private var usesStandardSize: Bool { panelWidth == 404 && AppSettings.shared.notePanelHeight == 600 }
    private var panelHeight: CGFloat {
        // Fit all four general settings cards without changing the user's note size.
        if !isPinned && usesStandardSize && panelContentViewController?.settingsVisible == true { return 730 }
        return CGFloat(AppSettings.shared.notePanelHeight)
    }
    
    // MARK: - 状态
    
    private(set) var openedByHover = false
    private(set) var isHiding = false
    private(set) var isPinned = false
    private var sizeBeforePin: NSSize?
    private var updateModalActive = false
    var trackingNoteMenu = false
    var allowsAutomaticHide: Bool {
        !trackingNoteMenu && !isPinned && AppSettings.shared.panelDisplayMode == .edge &&
            openedByHover && AppSettings.shared.topAutoHide
    }
    private var transitionID = 0
    private(set) var hoverDisplayID: NSNumber?
    private var fixedDisplayID: NSNumber?

    private var panelContentViewController: NotchContentViewController?
    
    // MARK: - 初始化
    
    init(contentController: NotchContentViewController? = NotchContentViewController()) {
        panelContentViewController = contentController
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main ?? NSScreen.screens.first!
        let settings = AppSettings.shared
        let initialFrame = Self.frame(near: pointer, in: screen.visibleFrame,
                                      size: NSSize(width: CGFloat(settings.notePanelWidth), height: CGFloat(settings.notePanelHeight)))
        
        super.init(
            contentRect: initialFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        
        setupWindow()
        setupObservers()
    }
    
    // MARK: - 窗口配置
    
    private func setupWindow() {
        // 窗口属性
        animationBehavior = .none
        minSize = NSSize(width: AppSettings.minimumNotePanelWidth, height: AppSettings.minimumNotePanelHeight)
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        applyPanelLevel()
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        // 外观
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        // 允许成为 key window 以支持文本输入（搜索框、新建便签）
        hidesOnDeactivate = false
    }

    /// borderless 窗口默认不能成为 key，重写以支持文本输入
    override var canBecomeKey: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "f",
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           panelContentViewController?.focusSearch() == true { return true }
        return super.performKeyEquivalent(with: event)
    }
    override var canBecomeMain: Bool { true }
    
    // Keep the window for menu/edge events. Only its first presentation needs
    // the view tree and stored notes. Subsequent shows preserve the draft.
    private func prepareForDisplay() {
        guard let controller = panelContentViewController else { return }
        if contentView !== controller.view {
            contentView = controller.view
            initialFirstResponder = controller.view
        }
        controller.refreshHistoryIfNeeded()
    }
    
    private func setupObservers() {
        // 监听屏幕变化
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelSizeSettingChanged),
            name: .notePanelSizeSettingChanged,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelLevelNeedsUpdate(_:)),
            name: .panelAlwaysOnTopSettingChanged,
            object: nil
        )
    }

    @objc private func panelLevelNeedsUpdate(_ notification: Notification) {
        if let active = notification.userInfo?["modalActive"] as? Bool { updateModalActive = active }
        applyPanelLevel()
    }

    private func applyPanelLevel() {
        isFloatingPanel = isPinned
        level = isPinned && !updateModalActive ? .floating : .normal
    }

    /// Pinning belongs to this presentation, never to the saved reveal position.
    func setPinned(_ pinned: Bool) {
        guard isPinned != pinned else { return }
        if pinned {
            cancelHoverHide()
            sizeBeforePin = frame.size
        }
        isPinned = pinned
        if pinned { styleMask.insert(.resizable) }
        else {
            styleMask.remove(.resizable)
            if let sizeBeforePin, frame.size != sizeBeforePin { fitCurrentFrame(to: sizeBeforePin) }
            sizeBeforePin = nil
        }
        if !pinned && AppSettings.shared.panelDisplayMode == .edge {
            openedByHover = true
            hoverDisplayID = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        }
        applyPanelLevel()
        panelContentViewController?.refreshPinButton()
    }

    // MARK: - 位置计算
    
    static func frame(near pointer: NSPoint, in visibleFrame: NSRect, size: NSSize) -> NSRect {
        let area = visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(size.width, area.width)
        let height = min(size.height, area.height)
        var x = pointer.x + 12
        var y = pointer.y - height - 12
        if x + width > area.maxX { x = pointer.x - width - 12 }
        if y < area.minY { y = pointer.y + 12 }
        x = min(max(x, area.minX), area.maxX - width)
        y = min(max(y, area.minY), area.maxY - height)
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func frameNearPointer() -> NSRect? {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return nil }
        return Self.frame(near: pointer, in: screen.visibleFrame, size: NSSize(width: panelWidth, height: panelHeight))
    }

    func settingsPresentationChanged() {
        guard usesStandardSize, !isPinned else { return }
        if openedByHover, let screen {
            let target = AppSettings.shared.revealPosition.panelFrame(in: screen.visibleFrame,
                size: NSSize(width: panelWidth, height: panelHeight))
            setFrame(target, display: true)
        } else {
            applyCurrentSize()
        }
    }

    @objc private func panelSizeSettingChanged() {
        applyCurrentSize(useSettings: true)
    }

    /// 固定时保留临时尺寸；只有设置页显式修改宽高才更新常规尺寸。
    func applyCurrentSize(useSettings: Bool = false) {
        guard let screen = NSScreen.screens.first(where: {
            $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY))
        }) ?? NSScreen.main else { return }

        if !isPinned && AppSettings.shared.panelDisplayMode == .fixed {
            positionFixedPanel(on: fixedScreen ?? screen)
            contentView?.layoutSubtreeIfNeeded()
            return
        }
        if !isPinned && openedByHover {
            showFromEdge(on: screen)
            return
        }

        let size = isPinned && !useSettings ? frame.size : NSSize(width: panelWidth, height: panelHeight)
        fitCurrentFrame(to: size)
        // An explicit settings edit changes the normal size; edge dragging never does.
        if isPinned && useSettings { sizeBeforePin = frame.size }
    }

    private func fitCurrentFrame(to size: NSSize) {
        guard let screen = screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let width = min(size.width, area.width)
        let height = min(size.height, area.height)
        let x = min(max(frame.minX, area.minX), area.maxX - width)
        let y = min(max(frame.maxY - height, area.minY), area.maxY - height)
        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        contentView?.layoutSubtreeIfNeeded()
    }
    
    // MARK: - 公开方法
    
    /// 获取内容控制器
    var contentController: NotchContentViewController? {
        panelContentViewController?.isViewLoaded == true ? panelContentViewController : nil
    }
    
    /// 显示面板（展开）
    func show() {
        prepareForDisplay()
        if isPinned && isVisible {
            cancelHoverHide()
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
            return
        }
        transitionID += 1
        isHiding = false
        openedByHover = false
        hoverDisplayID = nil
        let targetFrame: NSRect
        if AppSettings.shared.panelDisplayMode == .fixed {
            guard let screen = fixedScreen else { return }
            positionFixedPanel(on: screen)
            targetFrame = frame
        } else {
            guard let nearPointer = frameNearPointer() else { return }
            targetFrame = nearPointer
        }

        // 激活应用使面板可接收键盘输入（搜索框、新建便签）
        NSApp.activate(ignoringOtherApps: true)

        let wasHidden = !isVisible
        setFrame(targetFrame, display: true)
        if wasHidden { alphaValue = 0 }
        makeKeyAndOrderFront(nil)
        fadeIn()
    }

    private var fixedScreen: NSScreen? {
        NSScreen.screens.first { fixedDisplayID != nil && $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == fixedDisplayID }
            ?? NSScreen.screens.first { $0.frame.contains(NSPoint(x: frame.midX, y: frame.midY)) }
            ?? NSScreen.main
    }

    private func positionFixedPanel(on screen: NSScreen) {
        fixedDisplayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        setFrame(AppSettings.shared.fixedPosition.panelFrame(in: screen.visibleFrame,
                 size: NSSize(width: panelWidth, height: panelHeight)), display: isVisible)
    }

    /// Switching presentation keeps the current content and editing state intact.
    func applyDisplaySettings() {
        if isPinned { return }
        if AppSettings.shared.panelDisplayMode == .fixed {
            guard let screen = fixedScreen else { return }
            transitionID += 1
            isHiding = false
            openedByHover = false
            hoverDisplayID = nil
            prepareForDisplay()
            positionFixedPanel(on: screen)
            alphaValue = 1
            orderFrontRegardless()
        } else {
            fixedDisplayID = nil
            if isVisible && openedByHover { applyCurrentSize() }
        }
    }

    /// 从设置选择的屏幕边缘或角落展开。
    func showFromEdge(on screen: NSScreen? = nil) {
        guard !isPinned, AppSettings.shared.edgeRevealActive else { return }
        prepareForDisplay()
        transitionID += 1
        isHiding = false
        openedByHover = true
        let pointer = NSEvent.mouseLocation
        guard let screen = screen ?? NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let frame = AppSettings.shared.revealPosition.panelFrame(
            in: screen.visibleFrame, size: NSSize(width: panelWidth, height: panelHeight))
        hoverDisplayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        let needsPreparation = !isVisible || self.frame != frame
        if needsPreparation {
            // Resolve Auto Layout and text wrapping before exposing the backing store.
            // Never animate frame/size: that can reveal an intermediate text layout.
            alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                context.allowsImplicitAnimation = false
                setFrame(frame, display: false)
                contentView?.layoutSubtreeIfNeeded()
                contentView?.displayIfNeeded()
            }
        }
        orderFrontRegardless()
        fadeIn()
    }

    private func fadeIn() {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }
    
    /// 隐藏面板（收起）
    func hide() {
        guard isVisible, !isHiding else { return }
        setPinned(false)
        transitionID += 1
        let id = transitionID
        isHiding = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.transitionID == id else { return }
                self.openedByHover = false
                self.hoverDisplayID = nil
                self.isHiding = false
                self.orderOut(nil)
                self.alphaValue = 1
            }
        })
    }

    func cancelHoverHide() {
        guard isHiding else { return }
        transitionID += 1
        isHiding = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.1
            animator().alphaValue = 1
        }
    }

    override func cancelOperation(_ sender: Any?) {
        hide()
    }
    
    // MARK: - 事件处理
    
    @objc private func screenDidChange() {
        if isPinned {
            applyCurrentSize()
        } else if AppSettings.shared.panelDisplayMode == .fixed {
            applyCurrentSize()
        } else if openedByHover {
            let pointer = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) {
                showFromEdge(on: screen)
            }
        } else if let targetFrame = frameNearPointer() {
            setFrame(targetFrame, display: isVisible)
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

extension Notification.Name {
    static let topRevealSettingChanged = Notification.Name("ClipboardNotes.topRevealSettingChanged")
    static let panelAlwaysOnTopSettingChanged = Notification.Name("ClipboardNotes.panelAlwaysOnTopSettingChanged")
    static let featureSettingsChanged = Notification.Name("ClipboardNotes.featureSettingsChanged")
    static let notePanelSizeSettingChanged = Notification.Name("ClipboardNotes.notePanelSizeSettingChanged")
}

// MARK: - 辅助扩展

extension NSScreen {
    /// 检查是否有刘海
    var hasNotch: Bool {
        return safeAreaInsets.top > 0
    }
    
    /// 获取刘海区域（如果存在）
    var notchRect: NSRect? {
        guard hasNotch else { return nil }
        
        let frame = self.frame
        let safeArea = safeAreaInsets
        
        return NSRect(
            x: frame.midX - (frame.width - safeArea.left - safeArea.right) / 2,
            y: frame.maxY - safeArea.top,
            width: frame.width - safeArea.left - safeArea.right,
            height: safeArea.top
        )
    }
}
