//
//  ClipboardNotesApp.swift
//  ClipboardNotes
//
//  macOS 刘海面板剪贴板与便签工具
//

import AppKit
import ApplicationServices
import UniformTypeIdentifiers

@main
enum ClipboardNotesApp {
    @MainActor
    static func main() {
        // LaunchServices can run this preflight as the installed app before and
        // after an upgrade. Never prompt, send a key or open the user's database.
        if CommandLine.arguments.contains("--check-paste-permission") {
            print("postEvents=\(CGPreflightPostEventAccess()) accessibility=\(AXIsProcessTrusted())")
            return
        }
        if CommandLine.arguments.contains("--check-screen-capture-permission") {
            print("screenCapture=\(ScreenCapturePermission.shared.granted)")
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // All windows, including the in-panel settings page, belong to AppKit.
        // A placeholder SwiftUI Settings scene can open an empty window at launch.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    private var notchPanel: NotchPanel?
    private var quickPanel: ClipboardQuickPanel?
    private var clipboardMonitor: ClipboardMonitor?
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var clipboardMenuItem: NSMenuItem?
    private var clipboardMenuSeparator: NSMenuItem?
    private var pauseMenuItem: NSMenuItem?
    private var hoverTimer: Timer?
    private var hoverExitTime: TimeInterval?
    private var hoverCandidateStartedAt: TimeInterval?
    private var hoverCandidateDisplayID: NSNumber?
    private let rustCore = RustCore.shared
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupApplicationMenu()
        guard rustCore.isAvailable else {
            showFatalError("无法打开数据库。请检查存储目录权限和磁盘空间；如使用外置盘，请连接后重新启动。")
            return
        }
        
        rustCore.trimHistory(to: AppSettings.shared.historyLimit)
        configureClipboardMonitor()

        // The fixed panel reads the active shortcut when building its footer.
        ClipboardHotKey.shared.onActivate = { [weak self] in
            if !CapturePanel.routeSingleKey(ClipboardHotKey.shared.activeShortcut) { self?.toggleQuickClipboard() }
        }
        if !applyClipboardShortcutForCurrentFeatureState() {
            print(ClipboardHotKey.shared.errorMessage ?? "快捷键注册失败")
        }

        configureCapture()
        setupStatusItem()
        setupNotchPanel()
        setupTopReveal()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(featureSettingsChanged),
            name: .featureSettingsChanged,
            object: nil
        )
        AppUpdater.shared.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // A second launch from Finder/Dock should reveal this menu-bar app.
        notchPanel?.show()
        return false // The reopen is handled; do not ask AppKit to open another window.
    }

    func applicationWillTerminate(_ notification: Notification) {
        hoverTimer?.invalidate()
        ClipboardHotKey.shared.stop()
        for command in CaptureCommand.allCases { command.hotkey.stop() }
        clipboardMonitor?.stop()
        NoteManager.shared.closeAll()
    }
    
    // MARK: - 菜单栏图标

    private func setupApplicationMenu() {
        let mainMenu = NSMenu()
        let appMenu = NSMenu(title: "note-todo")
        let settingsItem = appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        let quitItem = appMenu.addItem(withTitle: "退出 note-todo", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        mainMenu.addItem(withTitle: "note-todo", action: nil, keyEquivalent: "").submenu = appMenu

        // Preserve standard text editing shortcuts without SwiftUI's generated menu.
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        mainMenu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = editMenu
        NSApp.mainMenu = mainMenu
    }
    
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        
        if let button = statusItem?.button {
            button.action = #selector(statusItemClicked)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        
        // 右键菜单
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "显示/隐藏面板", action: #selector(togglePanel), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "新建便签", action: #selector(createNote), keyEquivalent: "n"))
        menu.addItem(.separator())
        for command in CaptureCommand.allCases {
            let item = menu.addItem(withTitle: command.title, action: #selector(captureMenuAction(_:)), keyEquivalent: "")
            item.representedObject = command.rawValue
        }
        let clipboardItem = NSMenuItem(title: "打开剪贴板", action: #selector(toggleClipboard), keyEquivalent: "")
        clipboardMenuItem = clipboardItem
        menu.addItem(clipboardItem)
        let clipboardSeparator = NSMenuItem.separator()
        clipboardMenuSeparator = clipboardSeparator
        menu.addItem(clipboardSeparator)
        
        let pauseItem = NSMenuItem(title: "暂停采集", action: #selector(togglePause), keyEquivalent: "")
        pauseItem.state = clipboardMonitor?.paused == true ? .on : .off
        pauseMenuItem = pauseItem
        menu.addItem(pauseItem)
        
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "打开设置", action: #selector(openSettings), keyEquivalent: ","))
        if AppUpdater.shared.isAvailable {
            menu.addItem(NSMenuItem(title: "检查更新…", action: #selector(checkForUpdates), keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where !item.isSeparatorItem {
            item.target = self
        }
        statusMenu = menu
        refreshStatusMenuForFeatures()
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        handleStatusItemClick(sender, event: NSApp.currentEvent)
    }

    func handleStatusItemClick(_ sender: NSStatusBarButton, event: NSEvent?) {
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            pauseMenuItem?.state = clipboardMonitor?.paused == true ? .on : .off
            for item in statusMenu?.items ?? [] {
                guard let raw = item.representedObject as? String, let command = CaptureCommand(rawValue: raw) else { continue }
                item.title = command.title + (command.hotkey.activeShortcut.map { "    " + $0.displayName } ?? "")
            }
            sender.highlight(true)
            defer { sender.highlight(false) }
            statusMenu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY - 4), in: sender)
        } else {
            togglePanel()
        }
    }

    @objc private func featureSettingsChanged() {
        configureClipboardMonitor()
        if !AppSettings.shared.clipboardFeatureEnabled, quickPanel?.isVisible == true {
            quickPanel?.dismiss(returnFocus: false)
        }
        _ = applyClipboardShortcutForCurrentFeatureState()
        refreshStatusMenuForFeatures()
        notchPanel?.contentController?.refreshFeatureAvailability()
    }

    private func applyClipboardShortcutForCurrentFeatureState() -> Bool {
        var shortcut = AppSettings.shared.clipboardShortcut
        shortcut.enabled = shortcut.enabled && AppSettings.shared.clipboardFeatureEnabled
        return ClipboardHotKey.shared.apply(shortcut)
    }

    private func configureClipboardMonitor() {
        let settings = AppSettings.shared
        guard settings.clipboardFeatureEnabled else {
            clipboardMonitor?.stop()
            clipboardMonitor = nil
            return
        }
        if clipboardMonitor == nil {
            let monitor = ClipboardMonitor()
            monitor.onNewContent = { [weak self] text, source in
                guard let self, self.rustCore.addClipboardText(text, sourceApp: source) else { return }
                self.didCaptureClipboard()
            }
            monitor.onNewImage = { [weak self] data in
                guard let self, self.rustCore.addClipboardImage(data) else { return }
                self.didCaptureClipboard()
            }
            clipboardMonitor = monitor
        }
        clipboardMonitor?.setPollInterval(settings.pollInterval)
        clipboardMonitor?.setPaused(settings.clipboardPaused)
        clipboardMonitor?.start()
    }

    private func didCaptureClipboard() {
        rustCore.trimHistory(to: AppSettings.shared.historyLimit)
        notchPanel?.contentController?.reloadClipboardHistory()
        quickPanel?.refreshHistoryIfVisible()
    }

    private func refreshStatusMenuForFeatures() {
        let enabled = AppSettings.shared.clipboardFeatureEnabled
        clipboardMenuItem?.isHidden = !enabled
        clipboardMenuSeparator?.isHidden = !enabled
        pauseMenuItem?.isHidden = !enabled
        statusItem?.button?.image = NSImage(
            systemSymbolName: enabled ? "doc.on.clipboard" : "note.text",
            accessibilityDescription: enabled ? "剪贴板与便签" : "便签"
        )
        statusItem?.button?.toolTip = enabled ?
            "剪贴板与便签 · 左键显示/隐藏 · 右键打开菜单" :
            "便签 · 左键显示/隐藏 · 右键打开菜单"
    }
    
    @objc private func openSettings() {
        guard let panel = notchPanel else { return }
        if !panel.isVisible {
            panel.show()
        }
        panel.contentController?.openSettings()
    }
    
    // MARK: - 刘海面板
    
    private func setupNotchPanel() {
        notchPanel = NotchPanel()
        notchPanel?.orderOut(nil) // 初始隐藏
        if AppSettings.shared.panelDisplayMode == .fixed {
            notchPanel?.applyDisplaySettings()
        }
    }

    private func configureCapture() {
        let session = CaptureSession.shared
        session.onActivity = { [weak self] active in
            guard let self else { return }
            if active {
                notchPanel?.cancelHoverHide()
            } else if quickPanel?.isVisible == true {
                quickPanel?.makeKey()
            }
            updateTopRevealMonitoring()
        }
        session.onText = { image in TextExtractionPanel.open(.capture(image)) }
        session.onCopy = { [weak self] image in
            guard let png = ScreenshotClipboard.write(image) else { return false }
            if let monitor = self?.clipboardMonitor, !monitor.paused,
               ScreenshotClipboard.fitsHistory(image, png: png) {
                monitor.onNewImage?(png)
            }
            return true
        }
        TextExtractionPanel.onCopy = { [weak self] text in
            guard ClipboardMonitor.write(content: text, kind: "text") else { return false }
            if let monitor = self?.clipboardMonitor, !monitor.paused {
                monitor.onNewContent?(text, nil)
            }
            return true
        }
        session.onShowText = TextExtractionPanel.openRecognized
        session.onCopyText = TextExtractionPanel.onCopy
        TextExtractionPanel.onDraft = { [weak self] text in
            guard let panel = self?.notchPanel else { return false }
            panel.show()
            return panel.contentController?.insertRecognizedDraft(text) == true
        }
        for command in CaptureCommand.allCases {
            command.hotkey.onActivate = { [weak self] in
                if !CapturePanel.routeSingleKey(command.hotkey.activeShortcut) { self?.runCapture(command) }
            }
            command.hotkey.apply(AppSettings.shared[command])
        }
    }

    @objc private func captureMenuAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let command = CaptureCommand(rawValue: raw) else { return }
        runCapture(command)
    }

    private func runCapture(_ command: CaptureCommand) {
        guard !AppUpdater.shared.isShowingModalAlert, NSApp.modalWindow == nil,
              !CaptureSession.shared.isActive else { return }
        switch command {
        case .area: CaptureSession.shared.start(.area)
        case .text: CaptureSession.shared.start(.text)
        case .window: CaptureSession.shared.start(.window)
        case .screen: CaptureSession.shared.start(.screen)
        case .scroll: CaptureSession.shared.start(.scroll)
        case .pin: CaptureSession.shared.start(.pin)
        case .file: recognizeFile()
        case .pasteboard: recognizePasteboard()
        case .pinClipboard: CaptureSession.shared.pinClipboard(.general)
        }
    }

    @objc private func recognizeFile() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.image]
        picker.prompt = "提取文字"
        NSApp.activate(ignoringOtherApps: true)
        if picker.runModal() == .OK, let url = picker.url { TextExtractionPanel.open(.file(url)) }
    }

    @objc private func recognizePasteboard() {
        let board = NSPasteboard.general
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            TextExtractionPanel.open(.data(data))
        } else {
            let alert = NSAlert()
            alert.messageText = "剪贴板里没有图片"
            alert.informativeText = "请先复制一张图片，或选择「识别图片文件」。"
            alert.runModal()
        }
    }

    private func setupTopReveal() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(topRevealSettingChanged),
            name: .topRevealSettingChanged,
            object: nil
        )
        updateTopRevealMonitoring()
    }

    @objc private func topRevealSettingChanged() {
        updateTopRevealMonitoring()
        notchPanel?.applyDisplaySettings()
    }

    private func updateTopRevealMonitoring() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        hoverExitTime = nil
        hoverCandidateStartedAt = nil
        hoverCandidateDisplayID = nil
        guard AppSettings.shared.edgeRevealActive, !CaptureSession.shared.isActive else { return }
        // Poll screen coordinates so hover works in our windows and other apps,
        // including when the pointer stops moving after leaving the panel.
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTopHover() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func updateTopHover() {
        guard AppSettings.shared.edgeRevealActive else { return }
        guard !AppUpdater.shared.isShowingModalAlert else { return }
        guard let panel = notchPanel else { return }
        if panel.isPinned {
            hoverExitTime = nil
            hoverCandidateStartedAt = nil
            hoverCandidateDisplayID = nil
            return
        }
        let pointer = NSEvent.mouseLocation
        let settings = AppSettings.shared
        let headerScreen = NSScreen.screens.first { screen in
            let headerHeight = max(24, screen.safeAreaInsets.top,
                                   screen.frame.maxY - screen.visibleFrame.maxY)
            return settings.revealPosition.contains(pointer, in: screen.frame,
                span: CGFloat(settings.topRevealWidth), topDepth: headerHeight)
        }
        if let headerScreen {
            let displayID = headerScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let now = ProcessInfo.processInfo.systemUptime
            let fullscreen = settings.fullscreenRevealGuard && isOtherAppFullscreen(on: headerScreen)
            let requiredDelay = fullscreen ? max(settings.topRevealDelay, 0.45) : settings.topRevealDelay

            hoverExitTime = nil
            if !panel.isVisible && quickPanel?.isVisible != true {
                if hoverCandidateDisplayID != displayID {
                    hoverCandidateDisplayID = displayID
                    hoverCandidateStartedAt = now
                } else if hoverCandidateStartedAt == nil {
                    hoverCandidateStartedAt = now
                }
                if let startedAt = hoverCandidateStartedAt, now - startedAt >= requiredDelay {
                    panel.showFromEdge(on: headerScreen)
                    hoverCandidateStartedAt = nil
                }
            } else if panel.isVisible && panel.openedByHover {
                if panel.hoverDisplayID != displayID {
                    panel.showFromEdge(on: headerScreen)
                } else {
                    // Re-entry only reverses fading; it must not resize/re-layout.
                    panel.cancelHoverHide()
                }
            }
            return
        }
        hoverCandidateStartedAt = nil
        hoverCandidateDisplayID = nil
        guard panel.isVisible, panel.allowsAutomaticHide else {
            hoverExitTime = nil
            return
        }
        // Allow crossing into the panel, clicking controls, and using modal dialogs.
        if panel.frame.insetBy(dx: -4, dy: -4).contains(pointer) ||
            NSEvent.pressedMouseButtons != 0 || NSApp.modalWindow != nil ||
            panel.attachedSheet != nil {
            panel.cancelHoverHide()
            hoverExitTime = nil
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if hoverExitTime == nil { hoverExitTime = now }
        if now - (hoverExitTime ?? now) >= max(0, settings.topHideDelay) {
            panel.hide()
            hoverExitTime = nil
        }
    }

    private func isOtherAppFullscreen(on screen: NSScreen) -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        let pid = frontmost.processIdentifier
        return windows.contains { window in
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? NSNumber,
                  ownerPID.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let rawBounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: rawBounds) else { return false }
            return bounds.intersects(screen.frame.insetBy(dx: 1, dy: 1)) &&
                bounds.width >= screen.frame.width * 0.95 &&
                bounds.height >= screen.frame.height * 0.95
        }
    }

    private func setupQuickPanel() {
        let panel = ClipboardQuickPanel()
        panel.onOpenFullPanel = { [weak self] in
            self?.notchPanel?.show()
            self?.notchPanel?.contentController?.openClipboard()
        }
        quickPanel = panel
    }

    @objc private func toggleQuickClipboard() {
        guard !CaptureSession.shared.isActive else { return }
        guard AppSettings.shared.clipboardFeatureEnabled else { return }
        guard !AppUpdater.shared.isShowingModalAlert else { return }
        if quickPanel == nil { setupQuickPanel() }
        guard let panel = quickPanel else { return }
        if panel.isVisible {
            panel.dismiss(returnFocus: true)
        } else {
            if AppSettings.shared.panelDisplayMode == .edge && notchPanel?.isPinned != true { notchPanel?.hide() }
            panel.show()
        }
    }
    
    @objc private func togglePanel() {
        guard let panel = notchPanel else { return }
        
        if panel.isVisible {
            panel.hide()
        } else {
            panel.show()
        }
    }
    
    @objc private func toggleClipboard() {
        guard AppSettings.shared.clipboardFeatureEnabled else { return }
        guard let panel = notchPanel else { return }
        if panel.isVisible && panel.isKeyWindow && panel.contentController?.isShowingClipboard == true {
            panel.hide()
        } else {
            panel.show()
            panel.contentController?.openClipboard()
        }
    }

    @objc private func togglePause() {
        guard AppSettings.shared.clipboardFeatureEnabled else { return }
        clipboardMonitor?.togglePause()
        AppSettings.shared.clipboardPaused = clipboardMonitor?.paused ?? false
    }
    
    @objc private func createNote() {
        // 展开面板并聚焦便签输入框（面板内新增）
        guard let panel = notchPanel else { return }
        if !panel.isVisible {
            panel.show()
        }
        panel.contentController?.focusNoteInput()
    }
    
    @objc private func checkForUpdates() {
        AppUpdater.shared.checkForUpdates(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard TextExtractionPanel.confirmTermination() else { return .terminateCancel }
        // Sparkle also goes through normal application termination. Never lose a draft.
        if notchPanel?.contentController?.saveDraftBeforeTermination() == false {
            return .terminateCancel
        }
        return .terminateNow
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
    
    private func showFatalError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "启动失败"
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: "退出")
        alert.runModal()
        NSApp.terminate(nil)
    }
}
