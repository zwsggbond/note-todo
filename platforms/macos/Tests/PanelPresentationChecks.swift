import AppKit

@main
struct PanelPresentationChecks {
    @MainActor
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let originalApplication = NSWorkspace.shared.frontmostApplication
        app.finishLaunching()
        let defaults = UserDefaults.standard
        let keys = ["panel.displayMode", "panel.fixedPosition", "panel.topReveal", "panel.revealPosition",
                    "panel.notePanelWidth", "panel.notePanelHeight", "panel.alwaysOnTop",
                    "panel.topRevealDelay", "panel.topHideDelay", "panel.topAutoHide",
                    "panel.topRevealWidth", "panel.fullscreenRevealGuard", "features.clipboard.enabled", "appearance.theme"]
        let values = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, values) {
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }
            originalApplication?.activate(options: [])
        }
        keys.forEach { defaults.removeObject(forKey: $0) }
        let settings = AppSettings.shared
        settings.notePanelWidth = 320
        settings.notePanelHeight = 600
        let panel = NotchPanel(contentController: nil)
        precondition(panel.level == .normal && !panel.isFloatingPanel)
        let view = SettingsView(frame: .zero, storageInfo: ("测试数据库", false))
        panel.contentView = view
        defer { panel.orderOut(nil) }
        let observer = NotificationCenter.default.addObserver(forName: .topRevealSettingChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { panel.applyDisplaySettings() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        panel.show()
        let mode = popup(in: view, containing: "固定展示")
        precondition(mode.indexOfSelectedItem == 0 && settings.edgeRevealActive)
        precondition(popup(in: view, containing: "左上角").numberOfItems == 8)
        precondition(!descendants(view).compactMap { $0 as? NSButton }.contains { $0.title == "主面板始终置顶" })
        let content = panel.contentView
        let frame = panel.frame
        let revealNotifications = NotificationCounts()
        let delayObserver = NotificationCenter.default.addObserver(forName: .topRevealSettingChanged, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { revealNotifications.count += 1 }
        }
        defer { NotificationCenter.default.removeObserver(delayObserver) }
        panel.setPinned(true)
        precondition(panel.isPinned && panel.level == .floating && panel.isFloatingPanel)
        precondition(!panel.allowsAutomaticHide)
        precondition(panel.contentView === content && panel.frame == frame && panel.isVisible)
        precondition(!panel.openedByHover && settings.panelDisplayMode == .edge && settings.topAutoHide)
        precondition(revealNotifications.count == 0, "Changing level must not reset hover presentation")
        let revealDelay = field(in: view, label: "展开延迟")
        let hideDelay = field(in: view, label: "收起延迟")
        let revealStepper = stepper(in: view, label: "微调展开延迟")
        let hideStepper = stepper(in: view, label: "微调收起延迟")
        precondition(revealDelay.stringValue == "0.18" && hideDelay.stringValue == "0.30")
        for control in [revealStepper, hideStepper] {
            precondition(control.minValue == 0 && control.maxValue == 10 && control.increment == 0.05)
        }
        revealDelay.stringValue = "0.27"
        revealDelay.sendAction(revealDelay.action, to: revealDelay.target)
        hideDelay.stringValue = "2.35"
        view.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: hideDelay))
        precondition(settings.topRevealDelay == 0.27 && settings.topHideDelay == 2.35)
        precondition(revealStepper.doubleValue == 0.27 && hideStepper.doubleValue == 2.35)
        precondition(revealNotifications.count == 2, "Each delay commit must reset existing hover timers")
        for invalid in ["", "invalid", "nan", "inf", "0.271"] {
            revealDelay.stringValue = invalid
            revealDelay.sendAction(revealDelay.action, to: revealDelay.target)
            hideDelay.stringValue = invalid
            view.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: hideDelay))
            precondition(revealDelay.stringValue == "0.27" && hideDelay.stringValue == "2.35")
            precondition(settings.topRevealDelay == 0.27 && settings.topHideDelay == 2.35)
        }
        revealStepper.doubleValue = 0.32
        revealStepper.sendAction(revealStepper.action, to: revealStepper.target)
        hideStepper.doubleValue = 2.40
        hideStepper.sendAction(hideStepper.action, to: hideStepper.target)
        precondition(settings.topRevealDelay == 0.32 && settings.topHideDelay == 2.40)
        precondition(revealDelay.stringValue == "0.32" && hideDelay.stringValue == "2.40")
        choose(popup(in: view, containing: "宽（360 pt）"), at: 2)
        settingSwitch(in: view, title: "全屏应用中提高触发门槛").performClick(nil)
        precondition(settings.topRevealDelay == 0.32 && settings.topHideDelay == 2.40)
        let autoHide = settingSwitch(in: view, title: "鼠标移开后自动收起")
        autoHide.performClick(nil)
        precondition(revealDelay.isEnabled && revealStepper.isEnabled && !hideDelay.isEnabled && !hideStepper.isEnabled)
        autoHide.performClick(nil)
        let topReveal = settingSwitch(in: view, title: "边缘悬停唤起")
        topReveal.performClick(nil)
        precondition(!revealDelay.isEnabled && !revealStepper.isEnabled && !hideDelay.isEnabled && !hideStepper.isEnabled)
        topReveal.performClick(nil)
        precondition(revealDelay.isEnabled && revealStepper.isEnabled && hideDelay.isEnabled && hideStepper.isEnabled)
        try render(view, name: "edge")

        choose(mode, at: 1)
        precondition(settings.panelDisplayMode == .fixed && !settings.edgeRevealActive)
        precondition(panel.level == .floating && panel.isFloatingPanel)
        precondition(!revealDelay.isEnabled && !revealStepper.isEnabled && !hideDelay.isEnabled && !hideStepper.isEnabled)
        panel.setPinned(false)
        panel.applyDisplaySettings()
        precondition(!panel.isPinned && panel.level == .normal && !panel.isFloatingPanel)
        precondition(settings.panelDisplayMode == .fixed && panel.isVisible && panel.contentView === content)
        precondition(panel.isVisible && !panel.openedByHover)
        let positions = popup(in: view, containing: "屏幕中央")
        precondition(positions.numberOfItems == 9 && positions.indexOfSelectedItem == 8)
        precondition(!descendants(view).compactMap { $0 as? NSSwitch }.contains { $0.identifier?.rawValue == "边缘悬停唤起" })
        try render(view, name: "fixed")

        for position in RevealPosition.allCases {
            choose(positions, at: position.rawValue)
            let screen = panel.screen!
            let expected = position.panelFrame(in: screen.visibleFrame, size: NSSize(width: 320, height: 600))
            precondition(panel.frame == expected, "Fixed position \(position) must match \(expected), got \(panel.frame)")
            let content = panel.contentView
            panel.showFromEdge(on: screen)
            precondition(panel.frame == expected && !panel.openedByHover, "Fixed mode must reject edge opens")
            settings.notePanelWidth = 480
            panel.applyCurrentSize()
            precondition(panel.frame == position.panelFrame(in: screen.visibleFrame, size: NSSize(width: 480, height: 600)))
            precondition(panel.contentView === content, "Resizing must preserve the existing content")
            settings.notePanelWidth = 320
            panel.applyCurrentSize()
            panel.show()
            precondition(panel.frame == expected, "Manual reopen must use the fixed position")
        }
        panel.hide()
        panel.applyDisplaySettings()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        precondition(panel.isVisible && panel.alphaValue == 1 && !panel.isHiding, "Mode switch must cancel an in-flight hide")
        panel.orderOut(nil)
        panel.showFromEdge()
        precondition(!panel.isVisible, "An edge trigger cannot reopen a manually hidden fixed panel")
        panel.show()

        settings.revealPosition = .topRight
        choose(mode, at: 0)
        precondition(settings.edgeRevealActive && settings.revealPosition == .topRight)
        precondition(panel.level == .normal && !panel.isFloatingPanel)
        panel.showFromEdge(on: panel.screen)
        precondition(panel.openedByHover)
        choose(mode, at: 1)
        precondition(!panel.openedByHover && panel.isVisible)
        for _ in 0..<3 {
            choose(mode, at: 0)
            choose(mode, at: 1)
        }
        // Both categories and mode-specific controls must rebuild without duplicate layout constraints.
        let categories = descendants(view).compactMap { $0 as? NSSegmentedControl }.first { $0.label(forSegment: 0) == "面板" }!
        precondition(categories.segmentCount == 4 && categories.label(forSegment: 3) == "截图")
        precondition((0..<4).allSatisfy { categories.image(forSegment: $0) != nil })
        categories.selectedSegment = 3
        categories.sendAction(categories.action, to: categories.target)
        view.layoutSubtreeIfNeeded()
        let rows = descendants(view).compactMap { $0 as? CaptureShortcutControls }
        precondition(rows.count == CaptureCommand.allCases.count + CaptureKey.allCases.count)
        precondition(rows.allSatisfy { $0.recorder.isEnabled && $0.recorder.bounds.width >= 60 })
        for label in ["启用区域截图快捷键", "启用截图提取文字快捷键", "启用框选长截图快捷键", "启用取消 / 关闭快捷键"] {
            precondition(descendants(view).contains { $0.identifier?.rawValue == label })
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        let deadline = Date(timeIntervalSinceNow: 2)
        while !panel.isKeyWindow && Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: deadline, inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
        try render(view, name: "capture-settings")
        let shortcuts = rows.first { if case .local(.closeWindow) = $0.binding { return true }; return false }!
        shortcuts.scrollToVisible(shortcuts.bounds)
        try render(view, name: "capture-settings-actions")
        rows.last?.scrollToVisible(rows.last!.bounds)
        try render(view, name: "capture-settings-local")
        precondition(view.fittingSize.width <= 320 && panel.frame.width == 320)
        try checkCaptureRecorder(in: view, panel: panel, rows: rows)
        categories.selectedSegment = 1
        categories.sendAction(categories.action, to: categories.target)
        categories.selectedSegment = 0
        categories.sendAction(categories.action, to: categories.target)
        precondition(popup(in: view, containing: "屏幕中央").indexOfSelectedItem == 8)
        choose(mode, at: 0)
        precondition(field(in: view, label: "展开延迟") === revealDelay && field(in: view, label: "收起延迟") === hideDelay)
        precondition(revealDelay.stringValue == "0.32" && hideDelay.stringValue == "2.40")
        precondition(settings.topRevealDelay == 0.32 && settings.topHideDelay == 2.40)
        try render(view, name: "custom-delays")
        checkTemporaryPin(panel: panel)
        checkUpdateModalLevels(panel: panel)
        try checkPinButton()
        try checkNotePresentation()
        checkSettingsHeight()
        try checkAdaptiveNotesAndResize()
        try checkDimensionInput(panel: panel, view: view)
        print("PASS: temporary pin, automatic-hide eligibility, moved-frame preservation/original-anchor reopen, modal pin restoration, editable delays, AppKit mode controls and nine anchors")
    }

    @MainActor
    private static func checkDimensionInput(panel: NotchPanel, view: SettingsView) throws {
        panel.show()
        let width = field(in: view, label: "面板宽度")
        let height = field(in: view, label: "面板高度")
        var notifications = 0
        view.onPanelSizeChange = { notifications += 1; panel.applyCurrentSize(useSettings: true) }
        defer { view.onPanelSizeChange = nil }
        let before = AppSettings.shared.notePanelWidth
        for invalid in ["", "invalid", "450pt", "450.5", "999999999999999999999999"] {
            width.stringValue = invalid
            width.sendAction(width.action, to: width.target)
            precondition(AppSettings.shared.notePanelWidth == before && width.stringValue == String(Int(before)))
        }
        width.scrollToVisible(width.bounds)
        width.selectText(nil)
        let editor = width.currentEditor() as! NSTextView
        editor.string = "450"
        let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                    timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                    characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        panel.sendEvent(enter)
        precondition(AppSettings.shared.notePanelWidth == 450 && panel.frame.width == 450)
        precondition(panel.firstResponder === editor, "Size Enter must preserve input focus")
        precondition(stepper(in: view, label: "微调面板宽度").doubleValue == 450)
        height.stringValue = "9000"
        height.sendAction(height.action, to: height.target)
        precondition(AppSettings.shared.notePanelHeight == 900 && height.stringValue == "900")
        let step = stepper(in: view, label: "微调面板宽度")
        step.doubleValue = 460
        step.sendAction(step.action, to: step.target)
        precondition(AppSettings.shared.notePanelWidth == 460 && panel.frame.width == 460)
        precondition(notifications >= 2)
        try render(view, name: "dimension-input")
    }

    @MainActor
    private static func checkAdaptiveNotesAndResize() throws {
        let settings = AppSettings.shared
        let longBody = (1...45).map { "第\($0)行：完整便签正文随窗口宽度自动换行，使用列表滚动查看。" }.joined(separator: "\n") + "\n"
        let controller = NotchContentViewController(initialNotes: [
            NoteItem(id: "long-note", title: "长便签", body: longBody, color: "yellow"),
            NoteItem(id: "short-note", title: "末尾便签", body: "最后一张仍然可达", color: "blue")
        ], storageInfo: ("测试数据库", false))
        let panel = NotchPanel(contentController: controller)
        defer { panel.orderOut(nil) }
        panel.show()
        precondition(!panel.styleMask.contains(.resizable))
        let originalSize = panel.frame.size
        let savedSize = NSSize(width: settings.notePanelWidth, height: settings.notePanelHeight)
        panel.setPinned(true)
        precondition(panel.styleMask.contains(.resizable))
        precondition(panel.minSize == NSSize(width: 320, height: 200))
        precondition(panel.maxSize.width > 600 && panel.maxSize.height > 900)
        panel.setContentSize(panel.minSize)
        controller.focusNoteInput()
        controller.view.layoutSubtreeIfNeeded()
        precondition(panel.frame.size == panel.minSize && controller.view.bounds.size == panel.minSize)
        let notes = descendants(controller.view).compactMap { $0 as? NotesView }.first!
        let save = button(in: notes, titled: "保存")
        let editor = notes.preferredInputResponder as! NSTextView
        precondition(editor.enclosingScrollView!.contentSize.height >= 24)
        precondition(notes.bounds.contains(save.convert(save.bounds, to: notes)), "Save must fit at 320 × 200")
        editor.setMarkedText(" ", selectedRange: NSRange(location: 1, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText() && editor.string == " ")
        let saveEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        precondition(!editor.performKeyEquivalent(with: saveEvent),
                     "Save shortcut must remain with the input method while text is marked")
        precondition(notes.isEditing && editor.hasMarkedText(), "Composition must retain the draft")
        var compositionError: String?
        notes.onError = { compositionError = $0 }
        precondition(!notes.saveEditing() && compositionError == nil, "Saving marked text must leave the input method in control")
        notes.onError = nil
        editor.unmarkText()
        editor.string = ""
        try render(controller.view, name: "compact-editor")
        editor.string = "从设置返回后继续编辑"
        let selection = NSRange(location: 2, length: 2)
        editor.setSelectedRange(selection)
        let shortcut = descendants(controller.view).compactMap { $0 as? NSButton }
            .first { $0.toolTip == "配置剪贴板全局快捷键" }!
        shortcut.performClick(nil)
        let settingsView = descendants(controller.view).compactMap { $0 as? SettingsView }.first!
        let categories = descendants(settingsView).compactMap { $0 as? NSSegmentedControl }
            .first { $0.label(forSegment: 0) == "面板" }!
        precondition(!settingsView.isHidden && categories.selectedSegment == 1)
        let settingsScroll = descendants(settingsView).compactMap { $0 as? NSScrollView }.first!
        settingsScroll.scrollerStyle = .legacy
        controller.view.layoutSubtreeIfNeeded()
        precondition(settingsView.fittingSize.width <= 320 && panel.frame.width == 320,
                     "Shortcut controls and a non-overlay scrollbar must fit the minimum panel")
        precondition(panel.firstResponder !== editor)
        categories.selectedSegment = 2
        categories.sendAction(categories.action, to: categories.target)
        controller.view.layoutSubtreeIfNeeded()
        let swatches = descendants(settingsView).compactMap { $0 as? NSButton }
            .filter { button in ThemeStyle.allCases.contains { $0.title == button.toolTip } }
        precondition(swatches.count == ThemeStyle.allCases.count)
        let originalTheme = settings.themeStyle
        for (style, swatch) in zip(ThemeStyle.allCases, swatches) {
            let rect = swatch.convert(swatch.bounds, to: settingsView)
            precondition(rect.minX >= 0 && rect.maxX <= settingsView.bounds.width && rect.width >= 34)
            swatch.sendAction(swatch.action, to: swatch.target)
            precondition(settings.themeStyle == style)
            precondition(swatches.filter { $0.accessibilityValue() as? String == "已选中" }.count == 1)
            precondition(editor.string == "从设置返回后继续编辑" && editor.selectedRange() == selection)
        }
        settings.themeStyle = originalTheme
        NotificationCenter.default.post(name: .themeChanged, object: nil)
        button(in: settingsView, titled: "返回").performClick(nil)
        precondition(panel.firstResponder === editor && editor.selectedRange() == selection)
        precondition(editor.string == "从设置返回后继续编辑")
        controller.openSettings()
        controller.focusNoteInput()
        precondition(panel.firstResponder === editor && editor.selectedRange() == selection)
        precondition(editor.string == "从设置返回后继续编辑" && settingsView.isHidden)
        notes.cancelEditing()
        // Keep the widest test frame inside the work area regardless of mouse position.
        // Otherwise applyCurrentSize correctly clamps the frame and hides a resize regression.
        let area = panel.screen!.visibleFrame.insetBy(dx: 8, dy: 8)
        panel.setFrameTopLeftPoint(NSPoint(x: area.minX, y: area.maxY))
        var narrowHeight: CGFloat = 0
        for width in [320.0, 600.0, 800.0] {
            panel.setContentSize(NSSize(width: width, height: 500))
            for _ in 0..<4 { controller.view.layoutSubtreeIfNeeded() }
            let cards = descendants(controller.view).compactMap { $0 as? NoteCardView }
            let card = cards.first { $0.noteID == "long-note" }!
            let text = descendants(card).compactMap { $0 as? NSTextView }.first!
            precondition(descendants(card).allSatisfy { !($0 is NSScrollView) })
            precondition(text.string == longBody && text.bounds.height > 180)
            let manager = text.layoutManager!, container = text.textContainer!
            manager.ensureLayout(for: container)
            precondition(text.bounds.height >= manager.usedRect(for: container).maxY + 4)
            if width == 320 { narrowHeight = text.bounds.height }
            else { precondition(text.bounds.height < narrowHeight, "Widening must reflow the note") }
            let last = cards.first { $0.noteID == "short-note" }!
            last.scrollToVisible(last.bounds)
            controller.view.layoutSubtreeIfNeeded()
            precondition(!last.visibleRect.isEmpty, "Outer scrolling must reach the last note")
            try render(controller.view, name: "adaptive-notes-\(Int(width))")
        }
        // Live resizing is temporary and must not overwrite the normal dimensions.
        let resizedFrame = panel.frame
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: panel)
        precondition(NSSize(width: settings.notePanelWidth, height: settings.notePanelHeight) == savedSize)
        panel.applyCurrentSize()
        precondition(panel.frame == resizedFrame && panel.contentView === controller.view)
        panel.setPinned(false)
        precondition(!panel.styleMask.contains(.resizable) && panel.frame.size == originalSize)
        precondition(panel.frame.minX == resizedFrame.minX && panel.frame.maxY == resizedFrame.maxY)
        for mode in [PanelDisplayMode.edge, .fixed] {
            settings.panelDisplayMode = mode
            panel.show()
            let normalSize = panel.frame.size
            for _ in 0..<2 {
                panel.setPinned(true)
                panel.setContentSize(NSSize(width: 350, height: 250))
                panel.setPinned(true) // Repeated pinning must not replace the snapshot.
                panel.setPinned(false)
                precondition(panel.frame.size == normalSize)
            }
            panel.setPinned(true)
            panel.setContentSize(NSSize(width: 800, height: 500))
            panel.hide()
            precondition(!panel.isPinned && panel.frame.size == normalSize)
            panel.show()
            precondition(panel.frame.size == normalSize)
        }
        settings.panelDisplayMode = .edge
        let fresh = NotchPanel(contentController: nil)
        fresh.show()
        defer { fresh.orderOut(nil) }
        precondition(fresh.frame.size == originalSize && !fresh.isPinned)
        precondition(NSSize(width: settings.notePanelWidth, height: settings.notePanelHeight) == savedSize)
        panel.setPinned(true)
        settings.notePanelWidth = 468
        settings.notePanelHeight = 480
        NotificationCenter.default.post(name: .notePanelSizeSettingChanged, object: nil)
        let configuredSize = panel.frame.size
        precondition(configuredSize == NSSize(width: 468, height: 480))
        panel.setContentSize(NSSize(width: 800, height: 500))
        panel.setPinned(false)
        precondition(panel.frame.size == configuredSize, "Explicit settings edits must update the restored size")
        settings.notePanelWidth = savedSize.width
        settings.notePanelHeight = savedSize.height
        print("PASS: adaptive long notes, free expansion, temporary resizing and size restoration on unpin/hide")
    }

    @MainActor
    private static func checkSettingsHeight() {
        let settings = AppSettings.shared
        let saved = (settings.notePanelWidth, settings.notePanelHeight)
        defer { (settings.notePanelWidth, settings.notePanelHeight) = saved }
        let controller = NotchContentViewController(initialNotes: [], storageInfo: ("测试数据库", false))
        let panel = NotchPanel(contentController: controller)
        defer { panel.orderOut(nil) }
        settings.notePanelWidth = 404
        settings.notePanelHeight = 600
        panel.show()
        let notesSize = panel.frame.size
        controller.openSettings()
        precondition(panel.frame.height == min(730, panel.screen!.visibleFrame.height - 16))
        precondition(settings.notePanelHeight == 600)
        button(in: controller.view, titled: "返回").performClick(nil)
        precondition(panel.frame.size == notesSize)
        panel.setPinned(true)
        panel.setContentSize(NSSize(width: 440, height: 495))
        controller.openSettings()
        precondition(panel.frame.size == NSSize(width: 440, height: 495))
        button(in: controller.view, titled: "返回").performClick(nil)
        panel.setPinned(false)
        settings.notePanelHeight = 510
        panel.applyCurrentSize(useSettings: true)
        controller.openSettings()
        precondition(panel.frame.height == 510, "Respect custom panel sizes")
    }

    @MainActor
    private static func checkNotePresentation() throws {
        let settings = AppSettings.shared
        let original = settings.clipboardFeatureEnabled
        defer { settings.clipboardFeatureEnabled = original }
        settings.clipboardFeatureEnabled = true
        let content = "会议 📝\r\n整理输入法反馈"
        let controller = NotchContentViewController(initialNotes: [
            NoteItem(id: "paper", title: "unused", body: content, color: "blue")
        ], storageInfo: ("示例数据库", false))
        let panel = NotchPanel(contentController: controller)
        defer { panel.orderOut(nil) }
        panel.show()
        panel.setContentSize(NSSize(width: 320, height: 400))
        let view = controller.view
        view.layoutSubtreeIfNeeded()
        let children = descendants(view)
        let notes = children.compactMap { $0 as? NotesView }.first!
        let card = children.compactMap { $0 as? NoteCardView }.first!
        let body = descendants(card).compactMap { $0 as? NSTextView }.first!
        let search = children.compactMap { $0 as? NSSearchField }.first!
        let add = children.compactMap { $0 as? NSButton }.first { $0.toolTip == "新增便签" }!
        func frame(_ child: NSView) -> NSRect { child.convert(child.bounds, to: view) }
        func checkNeighbor(_ control: NSView) {
            view.layoutSubtreeIfNeeded()
            precondition(!search.isHiddenOrHasHiddenAncestor && !control.isHiddenOrHasHiddenAncestor)
            precondition(abs(frame(control).midY - frame(search).midY) <= 3 && frame(search).width > 120)
            precondition(frame(search).maxX <= frame(control).minX && frame(control).maxX <= view.bounds.maxX)
        }
        checkNeighbor(add)
        precondition(panel.initialFirstResponder === view && search.currentEditor() == nil,
                     "Opening notes must leave the search keyboard hint visible")
        precondition(panel.makeFirstResponder(view))
        let typed = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                     timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                     characters: "7", charactersIgnoringModifiers: "7", isARepeat: false, keyCode: 26)!
        panel.sendEvent(typed)
        precondition(search.currentEditor()?.string == "7", "Direct typing should forward the first key to search")
        search.stringValue = ""
        search.sendAction(search.action, to: search.target)
        panel.makeFirstResponder(nil)
        let storage = body.textStorage!
        func size(at offset: Int) -> CGFloat {
            (storage.attribute(.font, at: offset, effectiveRange: nil) as! NSFont).pointSize
        }
        precondition(body.string == content && size(at: 0) > size(at: storage.length - 1))
        let actions = descendants(card).compactMap { $0 as? NSButton }
        let row = actions.sorted { frame($0).minX < frame($1).minX }
        precondition(row.map { $0.accessibilityLabel() } == ["便签颜色", "复制全文", "编辑便签", "删除便签"])
        precondition(row.allSatisfy { !frame($0).intersects(frame(body)) && !($0.isHiddenOrHasHiddenAncestor) })
        precondition(zip(row, row.dropFirst()).allSatisfy { frame($0).maxX < frame($1).minX })
        row[2].performClick(nil)
        precondition(notes.editingNoteID == "paper" && notes.draftText == content)
        precondition(panel.firstResponder === notes.preferredInputResponder && search.isHiddenOrHasHiddenAncestor)
        notes.cancelEditing()
        let material = children.first { $0.identifier?.rawValue == "panel-material" }!
        precondition(material.isHidden == Theme.solidSurfaces)
        let menu = card.makeColorMenu()
        precondition(menu.items.map(\.title) == ["黄色", "蓝色", "绿色", "粉色"])
        precondition(menu.item(withTitle: "蓝色")?.state == .on)
        body.setSelectedRange(NSRange(location: 0, length: 2))
        var writes = [String]()
        notes.saveColor = { id, key in
            precondition(id == "paper")
            writes.append(key)
            return key != "pink"
        }
        var failure = ""
        notes.onError = { failure = $0 }
        let blue = card.layer!.backgroundColor!
        card.changeColor("blue")
        card.changeColor("pink")
        precondition(!failure.isEmpty && card.noteColor == "blue" && card.layer!.backgroundColor == blue)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "绿色"))
        precondition(writes == ["pink", "green"] && card.noteColor == "green" && card.layer!.backgroundColor != blue)
        precondition(body.string == content && body.selectedRange() == NSRange(location: 0, length: 2))
        try render(view, name: "note-paper")
        row[3].performClick(nil)
        precondition(notes.hasPendingDelete && notes.count == 1)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        precondition(!notes.hasPendingDelete && notes.count == 1)
        let find = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                    timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                    characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
        precondition(panel.performKeyEquivalent(with: find) && search.currentEditor() != nil)
        search.stringValue = "absent"
        search.sendAction(search.action, to: search.target)
        precondition(!notes.canReorder && notes.visibleCount == 0)
        let clear = button(in: notes, titled: "清空搜索")
        precondition(!clear.isHiddenOrHasHiddenAncestor)
        clear.performClick(nil)
        precondition(notes.canReorder && notes.visibleCount == 1 && search.stringValue.isEmpty)
        controller.openClipboard()
        let scope = descendants(view).first { $0.identifier?.rawValue == "clipboard-scope" }!
        checkNeighbor(scope)
        precondition(add.isHiddenOrHasHiddenAncestor)
        settings.clipboardFeatureEnabled = false
        controller.refreshFeatureAvailability()
        checkNeighbor(add)
        precondition(scope.isHiddenOrHasHiddenAncestor)
        notes.clear()
        view.layoutSubtreeIfNeeded()
        let emptyAction = button(in: notes, titled: "新建便签")
        precondition(!emptyAction.isHiddenOrHasHiddenAncestor && notes.bounds.contains(emptyAction.convert(emptyAction.bounds, to: notes)))
        emptyAction.performClick(nil)
        precondition(notes.isEditing && search.isHiddenOrHasHiddenAncestor)
        notes.cancelEditing()
        checkNeighbor(add)
        print("PASS: compact search/actions, color changes and failure rollback, text hierarchy, empty states and tab switching")
    }

    @MainActor
    private static func checkPinButton() throws {
        let settings = AppSettings.shared
        settings.clipboardFeatureEnabled = true
        let controller = NotchContentViewController(initialNotes: [], storageInfo: ("测试数据库", false))
        let panel = NotchPanel(contentController: controller)
        defer { panel.orderOut(nil) }
        panel.showFromEdge(on: NSScreen.main)
        panel.contentView?.layoutSubtreeIfNeeded()
        let pin = descendants(controller.view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "固定面板" }!
        let tabs = descendants(controller.view).compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 2 && $0.label(forSegment: 0) == "便签" }!
        let pinFrame = pin.convert(pin.bounds, to: controller.view)
        let tabsFrame = tabs.convert(tabs.bounds, to: controller.view)
        precondition(pinFrame.minX >= tabsFrame.maxX && pinFrame.maxX <= controller.view.bounds.maxX)
        precondition(pin.state == .off)
        try render(controller.view, name: "panel-unpinned")
        pin.performClick(nil)
        precondition(panel.isPinned && pin.state == .on && pin.accessibilityLabel() == "取消固定面板")
        try render(controller.view, name: "panel-pinned")
        pin.performClick(nil)
        precondition(!panel.isPinned && panel.allowsAutomaticHide && pin.state == .off)
        precondition(pin.accessibilityLabel() == "固定面板")
    }

    @MainActor
    private static func checkTemporaryPin(panel: NotchPanel) {
        let settings = AppSettings.shared
        settings.panelDisplayMode = .edge
        settings.topRevealEnabled = true
        settings.topAutoHide = true
        settings.revealPosition = .top
        let screen = panel.screen!
        panel.showFromEdge(on: screen)
        let original = panel.frame
        precondition(panel.allowsAutomaticHide)
        panel.hide()
        panel.setPinned(true)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        precondition(panel.isPinned && panel.isVisible && !panel.isHiding && !panel.allowsAutomaticHide)
        let moved = original.offsetBy(dx: 30, dy: -40)
        panel.setFrame(moved, display: true)
        panel.showFromEdge(on: screen)
        panel.show()
        precondition(panel.frame == moved, "A pinned presentation must not jump to its reveal position")
        panel.applyCurrentSize()
        precondition(panel.frame == moved, "Size application must preserve a pinned panel's moved position")
        panel.setPinned(false)
        precondition(panel.allowsAutomaticHide && panel.frame == moved && panel.level == .normal)
        panel.hide()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        precondition(!panel.isVisible && !panel.isPinned)
        panel.showFromEdge(on: screen)
        precondition(panel.frame == original, "Dragging must not overwrite the original reveal position")
        settings.panelAlwaysOnTop = true // Legacy preference must not enable presentation pinning.
        let fresh = NotchPanel(contentController: nil)
        precondition(!fresh.isPinned && fresh.level == .normal)
        settings.panelAlwaysOnTop = false
    }

    @MainActor
    private static func checkUpdateModalLevels(panel: NotchPanel) {
        let updater = AppUpdater()
        let auxiliary = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        auxiliary.isFloatingPanel = true
        auxiliary.level = .statusBar
        let ordinary = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        ordinary.level = .normal
        auxiliary.orderFrontRegardless()
        ordinary.orderFrontRegardless()
        defer {
            auxiliary.orderOut(nil)
            ordinary.orderOut(nil)
        }
        let content = panel.contentView
        let frame = panel.frame
        for (before, after) in [(true, false), (false, true), (true, true), (false, false)] {
            panel.setPinned(before)
            precondition(panel.level == (before ? .floating : .normal))
            updater.standardUserDriverWillShowModalAlert()
            precondition(updater.isShowingModalAlert && panel.level == .normal && auxiliary.level == .normal)
            precondition(ordinary.level == .normal)
            // Simulate a configuration change while the modal owns the window level.
            panel.setPinned(after)
            precondition(panel.level == .normal, "Changing pin state must not cover an active update modal")
            updater.standardUserDriverDidShowModalAlert()
            precondition(!updater.isShowingModalAlert)
            precondition(panel.level == (after ? .floating : .normal), "Modal completion must apply the current pin state")
            precondition(panel.isFloatingPanel == after, "Modal restoration must keep the floating-panel flag consistent")
            precondition(auxiliary.level == .statusBar && auxiliary.isFloatingPanel, "Other elevated panels must restore their captured level")
            precondition(ordinary.level == .normal, "Ordinary windows must retain their original level")
            precondition(panel.contentView === content && panel.frame == frame, "Modal restoration must preserve the existing panel content and position")
        }
    }

    @MainActor
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    @MainActor
    private static func popup(in view: NSView, containing title: String) -> NSPopUpButton {
        descendants(view).compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains(title) }!
    }

    @MainActor
    private static func button(in view: NSView, titled: String) -> NSButton {
        descendants(view).compactMap { $0 as? NSButton }.first { $0.title == titled }!
    }

    @MainActor
    private static func settingSwitch(in view: NSView, title: String) -> NSSwitch {
        descendants(view).compactMap { $0 as? NSSwitch }.first { $0.identifier?.rawValue == title }!
    }

    @MainActor
    private static func field(in view: NSView, label: String) -> NSTextField {
        descendants(view).compactMap { $0 as? NSTextField }.first { $0.isEditable && $0.accessibilityLabel() == label }!
    }

    @MainActor
    private static func stepper(in view: NSView, label: String) -> NSStepper {
        descendants(view).compactMap { $0 as? NSStepper }.first { $0.accessibilityLabel() == label }!
    }

    @MainActor
    private static func choose(_ popup: NSPopUpButton, at index: Int) {
        popup.selectItem(at: index)
        popup.sendAction(popup.action, to: popup.target)
    }

    @MainActor
    private static func checkCaptureRecorder(in view: NSView, panel: NotchPanel,
                                             rows: [CaptureShortcutControls]) throws {
        let row = rows.first { if case .local(.pin) = $0.binding { return true }; return false }!
        let saved = row.binding.saved
        defer { _ = row.binding.save(saved) }
        row.scrollToVisible(row.bounds)
        func record(_ code: UInt16, flags: NSEvent.ModifierFlags = [], on target: CaptureShortcutControls? = nil) {
            let row = target ?? row
            row.recorder.beginRecording()
            precondition(row.recorder.isRecording, "Recorder should hold key focus")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            precondition(row.recorder.processRecordingEvent(key) == nil && !row.recorder.isRecording)
        }
        let global = rows.first { if case .global(.area) = $0.binding { return true }; return false }!
        let original = global.binding.saved
        defer { _ = global.binding.save(original) }
        global.scrollToVisible(global.bounds)
        record(53, on: global)
        precondition(global.recorder.shortcut.keyCode == 53)
        record(35, on: global) // P, also the local pin command
        button(in: global, titled: "应用").performClick(nil)
        precondition(global.binding.saved.keyCode == 35 && global.binding.saved.modifiers == 0)
        global.toggle.state = .on
        global.toggle.sendAction(global.toggle.action, to: global.toggle.target)
        precondition(ClipboardHotKey.capture.activeShortcut == CaptureKey.pin.preset)
        global.toggle.state = .off
        global.toggle.sendAction(global.toggle.action, to: global.toggle.target)
        precondition(ClipboardHotKey.capture.activeShortcut == nil)
        print("PASS: single global key recording, apply, enable and unregister")
        row.scrollToVisible(row.bounds)
        record(53)
        precondition(row.recorder.shortcut == saved)
        record(17) // T conflicts with extract text in the same scope.
        button(in: row, titled: "应用").performClick(nil)
        precondition(row.binding.saved == saved)
        precondition(descendants(row).compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("冲突") })
        try render(view, name: "capture-settings-conflict")
        record(15, flags: [.option, .command, .control, .shift])
        precondition(row.binding.saved == saved)
        button(in: row, titled: "应用").performClick(nil)
        precondition(row.binding.saved.keyCode == 15 && row.binding.saved.enabled)
        row.toggle.state = .off
        row.toggle.sendAction(row.toggle.action, to: row.toggle.target)
        precondition(!row.binding.saved.enabled)
        let reset = descendants(row).compactMap { $0 as? NSButton }.first { $0.toolTip?.hasPrefix("恢复默认") == true }!
        reset.performClick(nil)
        precondition(row.binding.saved == CaptureKey.pin.preset && row.toggle.state == .on)
        precondition(view.fittingSize.width <= 320 && panel.frame.width == 320)
        print("PASS: narrow capture settings, recording, Esc, conflict, apply, toggle, reset")
    }

    @MainActor
    private static func render(_ view: NSView, name: String) throws {
        guard CommandLine.arguments.count > 1 else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try image.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("\(name).png"))
    }
}

@MainActor
private final class NotificationCounts {
    var count = 0
}
