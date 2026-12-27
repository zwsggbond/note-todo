import AppKit
import ServiceManagement

class SettingsView: ThemeRootView, NSTextFieldDelegate {
    var onBack: (() -> Void)?
    var onShortcutChange: (() -> Void)?
    var onHistoryLimitChange: (() -> Void)?
    var onClearHistory: (() -> Bool)?
    var onPanelSizeChange: (() -> Void)?

    private let desktopShortcutButton = NSButton(title: "创建桌面替身", target: nil, action: nil)
    private let desktopShortcutStatus = NSTextField(wrappingLabelWithString: "")
    private let storagePathLabel = NSTextField(wrappingLabelWithString: "")
    private var storageInfo: (path: String, available: Bool)?
    private let scroll = NSScrollView()
    private let stack = SettingsStackView()
    private enum Category: Int { case panel, clipboard, general, capture }
    private let categoryControl = PanelNavigation(labels: ["面板", "剪贴板", "通用", "截图"], trackingMode: .selectOne, target: nil, action: nil)
    private var sections: [(Category, PanelDisplayMode?, SettingsSectionView)] = []
    private var sectionWidthConstraints: [NSLayoutConstraint] = []
    private let clipboardFeatureSwitch = SettingsSwitch(title: "启用剪贴板")
    private let shortcutEnabled = SettingsSwitch(title: "启用全局快捷键")
    private let shortcutRecorder = ShortcutRecorder()
    private let applyShortcutButton = NSButton(title: "应用", target: nil, action: nil)
    private let resetShortcutButton = NSButton(title: "恢复默认", target: nil, action: nil)
    private let shortcutMessage = NSTextField(wrappingLabelWithString: "")
    private let pauseSwitch = SettingsSwitch(title: "暂停剪贴板采集")
    private let updateSwitch = SettingsSwitch(title: "自动检查更新")
    private let launchSwitch = SettingsSwitch(title: "登录时启动")
    private let topRevealSwitch = SettingsSwitch(title: "边缘悬停唤起")
    private let displayModePopup = NSPopUpButton()
    private let fixedPositionPopup = NSPopUpButton()
    private let autoHideSwitch = SettingsSwitch(title: "鼠标移开后自动收起")
    private let notePanelWidthField = NSTextField()
    private let notePanelWidthStepper = NSStepper()
    private let notePanelHeightField = NSTextField()
    private let notePanelHeightStepper = NSStepper()
    private let notePanelSizePresetControl = NSSegmentedControl()
    private let notePanelSizePresetHint = NSTextField(labelWithString: "")
    private let notePanelSizePresets: [(title: String, width: Double, height: Double)] = [
        ("简约", 320, 450),
        ("标准", 404, 600),
        ("舒适", 480, 750),
        ("宽大", 560, 800),
        ("最大", 600, 900),
    ]
    private let revealPositionPopup = NSPopUpButton()
    private let revealWidthPopup = NSPopUpButton()
    private let hideDelayField = NSTextField()
    private let hideDelayStepper = NSStepper()
    private let revealDelayField = NSTextField()
    private let revealDelayStepper = NSStepper()
    private let fullscreenGuardSwitch = SettingsSwitch(title: "全屏应用中提高触发门槛")
    private let revealWidths: [Double] = [160, 240, 360, 480]
    private var themeButtons: [NSButton] = []
    private let intervalPopup = NSPopUpButton()
    private let historyLimitPopup = NSPopUpButton()
    private let clearHistoryButton = NSButton(title: "清空剪贴板历史…", target: nil, action: nil)
    private let intervalValues: [Double] = [0.3, 0.5, 1, 2]
    private let historyLimitValues: [Int] = [50, 100, 200, 500, 1000, 2000, 5000]

    override init(frame: NSRect) {
        super.init(frame: frame)
        setupUI()
        refresh()
    }

    init(frame: NSRect, storageInfo: (path: String, available: Bool)) {
        self.storageInfo = storageInfo
        super.init(frame: frame)
        setupUI()
        refresh()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupUI()
        refresh()
    }

    func showClipboardCategory() {
        categoryControl.selectedSegment = Category.clipboard.rawValue
        categoryChanged()
    }

    func focusCategory() {
        window?.makeFirstResponder(categoryControl)
    }

    private func setupUI() {
        let back = NSButton(title: "返回", image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)!, target: self, action: #selector(backClicked))
        Theme.styleToolbarButton(back)
        back.controlSize = .large
        back.imageHugsTitle = true
        Theme.styleCard(back)
        back.widthAnchor.constraint(equalToConstant: 68).isActive = true
        back.contentTintColor = Theme.textSecondary
        let title = NSTextField(labelWithString: "设置")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = Theme.textPrimary
        Theme.styleNavigation(categoryControl)
        Theme.setSymbols(["macwindow", "doc.on.clipboard", "gearshape", "viewfinder"], on: categoryControl)
        categoryControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        categoryControl.selectedSegment = 0
        categoryControl.segmentDistribution = .fillEqually
        categoryControl.target = self
        categoryControl.action = #selector(categoryChanged)
        categoryControl.setAccessibilityLabel("设置分类")
        for item in [back, title, categoryControl, scroll] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        wantsLayer = true
        layer?.setThemeBackground(.clear)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .none
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.cardGap
        stack.edgeInsets = NSEdgeInsets(top: 6, left: Theme.pageInset, bottom: 20, right: Theme.pageInset)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            back.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            back.heightAnchor.constraint(equalToConstant: 32),
            back.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            title.centerXAnchor.constraint(equalTo: centerXAnchor),
            categoryControl.topAnchor.constraint(equalTo: back.bottomAnchor, constant: 14),
            categoryControl.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            categoryControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: categoryControl.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])

        addSection("启用剪贴板", symbol: "doc.on.clipboard", category: .clipboard, detail: "关闭后仍会保留历史和收藏。") { section in
        clipboardFeatureSwitch.target = self
        clipboardFeatureSwitch.action = #selector(clipboardFeatureChanged)
        section.setAccessory(clipboardFeatureSwitch)
        }

        addSection("全局快捷键", symbol: "keyboard", category: .clipboard, detail: "点击录制，按 Esc 取消。") { section in
        shortcutEnabled.target = self
        shortcutEnabled.action = #selector(shortcutToggled)
        section.setAccessory(shortcutEnabled)
        shortcutRecorder.toolTip = "点击录制，或用 Tab 聚焦后按空格 / Return 开始；Esc 取消。支持单键、方向键、功能键和修饰键组合。单键会拦截日常输入，建议搭配修饰键。系统保留的按键可能无法注册。"
        shortcutRecorder.setAccessibilityHelp(shortcutRecorder.toolTip)
        shortcutRecorder.onChange = { [weak self] in
            self?.showShortcutStatus()
            self?.onShortcutChange?()
        }
        applyShortcutButton.target = self
        applyShortcutButton.action = #selector(applyShortcut)
        applyShortcutButton.bezelStyle = .rounded
        resetShortcutButton.target = self
        resetShortcutButton.action = #selector(resetShortcut)
        resetShortcutButton.bezelStyle = .rounded
        applyShortcutButton.controlSize = .large
        resetShortcutButton.controlSize = .large
        // Long shortcut names and recording prompts must fit alongside a legacy scroll bar.
        section.addRow(shortcutRecorder)
        let shortcutRow = NSStackView(views: [applyShortcutButton, resetShortcutButton])
        shortcutRow.distribution = .fillEqually
        shortcutRow.spacing = 6
        section.addRow(shortcutRow)
        shortcutMessage.font = .systemFont(ofSize: 12)
        shortcutMessage.maximumNumberOfLines = 3
        section.addRow(shortcutMessage)
        }

        addSection("内容采集", symbol: "square.and.arrow.down", category: .clipboard, detail: "暂停后仍可查看已有记录。") { section in
        pauseSwitch.target = self
        pauseSwitch.action = #selector(pauseChanged)
        section.addRow(pauseSwitch)
        intervalPopup.addItems(withTitles: ["0.3 秒", "0.5 秒", "1 秒", "2 秒"])
        intervalPopup.target = self
        intervalPopup.action = #selector(intervalChanged)
        intervalPopup.setAccessibilityLabel("剪贴板采集间隔")
        intervalPopup.controlSize = .large
        section.addRow(valueRow("采集间隔", control: intervalPopup))
        }

        addSection("展示方式", symbol: "macwindow", category: .panel, detail: "选择面板打开方式。") { section in
            displayModePopup.addItems(withTitles: PanelDisplayMode.allCases.map(\.title))
            displayModePopup.target = self
            displayModePopup.action = #selector(displayModeChanged)
            displayModePopup.controlSize = .large
            displayModePopup.setAccessibilityLabel("展示方式")
            section.setAccessory(displayModePopup)
        }

        addSection("固定展示", symbol: "pin", category: .panel, mode: .fixed, detail: "启动后在指定位置保持展示；不响应边缘悬停，也不自动收起。") { section in
            fixedPositionPopup.addItems(withTitles: RevealPosition.allCases.map(\.title))
            fixedPositionPopup.target = self
            fixedPositionPopup.action = #selector(fixedPositionChanged)
            fixedPositionPopup.controlSize = .large
            fixedPositionPopup.setAccessibilityLabel("固定位置")
            section.addRow(valueRow("固定位置", control: fixedPositionPopup))
        }

        addSection("边缘唤起", symbol: "cursorarrow.motionlines", category: .panel, mode: .edge, detail: "悬停在屏幕边缘时展开。") { section in
        topRevealSwitch.target = self
        topRevealSwitch.action = #selector(topRevealChanged)
        topRevealSwitch.setAccessibilityLabel("鼠标悬停在所选位置时显示面板")
        section.setAccessory(topRevealSwitch)
        revealPositionPopup.addItems(withTitles: RevealPosition.edgePositions.map(\.title))
        revealWidthPopup.addItems(withTitles: ["窄（160 pt）", "标准（240 pt）", "宽（360 pt）", "更宽（480 pt）"])
        fullscreenGuardSwitch.target = self
        fullscreenGuardSwitch.action = #selector(hoverOptionsChanged)
        section.addRow(fullscreenGuardSwitch)
        for (label, popup) in [("唤起位置", revealPositionPopup), ("触发范围", revealWidthPopup)] {
            popup.target = self
            popup.action = #selector(hoverOptionsChanged)
            popup.setAccessibilityLabel(label)
            popup.controlSize = .large
            section.addRow(valueRow(label, control: popup))
        }
        section.addRow(valueRow("展开延迟", control: delayControl(
            field: revealDelayField, stepper: revealDelayStepper, label: "展开延迟",
            fieldAction: #selector(revealDelayFieldChanged), stepperAction: #selector(revealDelayStepperChanged)
        )))
        }

        addSection("自动收起", symbol: "arrow.up.to.line", category: .panel, mode: .edge, detail: "仅在悬停唤起后生效。") { section in
            autoHideSwitch.target = self
            autoHideSwitch.action = #selector(hoverOptionsChanged)
            section.setAccessory(autoHideSwitch)
            section.addRow(valueRow("收起延迟", control: delayControl(
                field: hideDelayField, stepper: hideDelayStepper, label: "收起延迟",
                fieldAction: #selector(hideDelayFieldChanged), stepperAction: #selector(hideDelayStepperChanged)
            )))
        }

        addSection("面板尺寸", symbol: "arrow.up.left.and.arrow.down.right", category: .panel, detail: "宽 320–600 pt，高 200–900 pt。") { section in
        notePanelSizePresetControl.segmentCount = notePanelSizePresets.count
        for (index, preset) in notePanelSizePresets.enumerated() {
            notePanelSizePresetControl.setLabel(preset.title, forSegment: index)
        }
        notePanelSizePresetControl.segmentStyle = .rounded
        notePanelSizePresetControl.controlSize = .regular
        notePanelSizePresetControl.segmentDistribution = .fillEqually
        notePanelSizePresetControl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notePanelSizePresetControl.target = self
        notePanelSizePresetControl.action = #selector(notePanelSizePresetChanged)
        notePanelSizePresetControl.setAccessibilityLabel("面板尺寸预设")
        notePanelSizePresetControl.setAccessibilityHelp("选择预设后，也可以在下方继续微调宽度和高度")
        notePanelSizePresetHint.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        notePanelSizePresetHint.textColor = Theme.textSecondary
        section.addRow(notePanelSizePresetControl)
        section.addRow(notePanelSizePresetHint)
        section.addRow(valueRow("内容宽度", control: dimensionControl(
            field: notePanelWidthField,
            stepper: notePanelWidthStepper,
            label: "面板宽度",
            minimum: AppSettings.minimumNotePanelWidth,
            maximum: AppSettings.maximumNotePanelWidth,
            fieldAction: #selector(notePanelWidthFieldChanged),
            stepperAction: #selector(notePanelWidthStepperChanged)
        )))
        section.addRow(valueRow("内容高度", control: dimensionControl(
            field: notePanelHeightField,
            stepper: notePanelHeightStepper,
            label: "面板高度",
            minimum: AppSettings.minimumNotePanelHeight,
            maximum: AppSettings.maximumNotePanelHeight,
            fieldAction: #selector(notePanelHeightFieldChanged),
            stepperAction: #selector(notePanelHeightStepperChanged)
        )))
        }

        addSection("主题外观", symbol: "paintpalette", category: .general, detail: "跟随系统明暗，选择配色后自动保存。") { section in
            let swatches = NSStackView()
            swatches.distribution = .fillEqually
            swatches.spacing = 2
            for (index, style) in ThemeStyle.allCases.enumerated() {
                let button = NSButton(title: String(style.title.prefix(2)), target: self, action: #selector(themeChanged(_:)))
                button.tag = index
                button.toolTip = style.title
                button.setAccessibilityLabel(style.title)
                button.font = .systemFont(ofSize: 12, weight: .medium)
                button.contentTintColor = Theme.textPrimary
                button.isBordered = false
                button.imagePosition = .imageAbove
                button.heightAnchor.constraint(equalToConstant: 56).isActive = true
                button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                themeButtons.append(button)
                swatches.addArrangedSubview(button)
            }
            section.addRow(swatches)
        }

        let canUpdate = AppUpdater.shared.isAvailable
        addSection(canUpdate ? "软件更新" : "本机源码版", symbol: "arrow.triangle.2.circlepath", category: .general,
                   detail: canUpdate ? "每日自动检查，安装前会提示。" : "更新时请拉取最新源码，重新构建并安装。") { section in
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
            let revision = Bundle.main.object(forInfoDictionaryKey: "SourceRevision") as? String
            let versionLabel = NSTextField(labelWithString: "当前版本 \(version)" + (revision.map { " · \($0)" } ?? ""))
            versionLabel.textColor = Theme.textSecondary
            section.addRow(versionLabel)
            guard canUpdate else { return }
            updateSwitch.target = self
            updateSwitch.action = #selector(updateChecksChanged)
            section.addRow(updateSwitch)
            let button = NSButton(title: "检查更新…", target: AppUpdater.shared,
                                  action: #selector(AppUpdater.checkForUpdates(_:)))
            button.bezelStyle = .rounded
            let notes = NSButton(title: "查看更新说明", target: self, action: #selector(openReleaseNotes))
            notes.bezelStyle = .rounded
            let links = NSStackView(views: [button, notes])
            links.distribution = .fillEqually
            section.addRow(links)
        }

        addSection("启动与快捷方式", symbol: "power", category: .general, detail: "登录后自动运行，或从桌面打开应用。") { section in
        launchSwitch.target = self
        launchSwitch.action = #selector(launchChanged)
        section.addRow(launchSwitch)
        desktopShortcutButton.target = self
        desktopShortcutButton.action = #selector(createDesktopShortcut)
        desktopShortcutButton.bezelStyle = .rounded
        desktopShortcutStatus.setAccessibilityLabel("桌面快捷方式状态")
        desktopShortcutStatus.isSelectable = true
        desktopShortcutStatus.font = .systemFont(ofSize: 12)
        desktopShortcutStatus.textColor = Theme.textSecondary
        desktopShortcutStatus.isHidden = true
        section.addRow(desktopShortcutStatus)
        let loginButton = NSButton(title: "打开登录项", target: self, action: #selector(openLoginSettings))
        loginButton.bezelStyle = .rounded
        let launchActions = NSStackView(views: [desktopShortcutButton, loginButton])
        launchActions.distribution = .fillEqually
        section.addRow(launchActions)
        }

        addSection("历史记录", symbol: "clock", category: .clipboard, detail: "清理历史会保留便签和收藏。") { section in
        historyLimitPopup.addItems(withTitles: historyLimitValues.map { "\($0) 条" })
        historyLimitPopup.target = self
        historyLimitPopup.action = #selector(historyLimitChanged)
        historyLimitPopup.setAccessibilityLabel("剪贴板历史保留条数")
        historyLimitPopup.controlSize = .large
        section.addRow(valueRow("历史保留上限", control: historyLimitPopup))
        clearHistoryButton.target = self
        clearHistoryButton.action = #selector(clearHistory)
        clearHistoryButton.bezelStyle = .rounded
        clearHistoryButton.controlSize = .large
        clearHistoryButton.hasDestructiveAction = true
        section.addRow(clearHistoryButton)
        }
        addSection("数据存储", symbol: "externaldrive", category: .general, detail: "选择空文件夹，自动迁移便签、历史、收藏和图片。") { section in
            let info = storageInfo ?? (RustCore.shared.storagePath, RustCore.shared.isAvailable)
            storagePathLabel.stringValue = info.path
            storagePathLabel.isSelectable = true
            storagePathLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            storagePathLabel.textColor = Theme.textSecondary
            storagePathLabel.lineBreakMode = .byCharWrapping
            storagePathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            storagePathLabel.setAccessibilityLabel("当前数据库路径")
            section.addRow(storagePathLabel)
            let button = NSButton(title: "更改存储位置…", target: self, action: #selector(changeStorageLocation))
            button.bezelStyle = .rounded
            button.isEnabled = info.available
            section.addRow(button)
        }
        categoryChanged()
    }

    private func addCaptureSections() {
        addSection("全局快捷键", symbol: "keyboard", category: .capture,
                   detail: "支持单键或组合键。录制后点应用并开启。全局单键会占用其他应用中的同一按键。") { section in
            for command in CaptureCommand.allCases {
                section.addRow(CaptureShortcutControls(.global(command)))
            }
        }

        func group(_ title: String, _ symbol: String, _ detail: String, keys: [CaptureKey]) {
            addSection(title, symbol: symbol, category: .capture, detail: detail) { section in
                for key in keys { section.addRow(CaptureShortcutControls(.local(key))) }
            }
        }
        group("选择范围", "viewfinder", "以下按键只在截图窗口中生效，可录制单键。", keys: [
            .area, .window, .switchMode, .screen, .selectAll
        ])
        group("截图操作", "photo.on.rectangle", "备用键也可以独立更改或关闭。", keys: [
            .scroll, .pin, .text, .save, .copy, .confirmCopy, .close, .closeWindow
        ])
        group("滚动长截图", "arrow.down.to.line", "长截图控制窗口获得焦点时生效。", keys: [
            .pauseResume, .undo, .finish
        ])
        group("预览与贴图", "magnifyingglass", "点按预览或贴图窗口后可以使用。", keys: [
            .zoomIn, .plus, .zoomOut, .fit, .annotate, .redo, .pencil, .marker, .mosaic
        ])
        addSection("网页整页截图", symbol: "globe", category: .capture,
                   detail: "该按键由浏览器管理。请在 Chrome 或 Edge 的扩展程序 → 键盘快捷键中修改。") { _ in }
    }

    @objc private func changeStorageLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "迁移到此文件夹"
        panel.message = "选择新存储位置，已有数据将自动迁移。迁移完成前请勿退出应用。"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let success = RustCore.shared.moveStorage(to: directory)
        storagePathLabel.stringValue = RustCore.shared.storagePath
        let alert = NSAlert()
        alert.messageText = success ? "数据已迁移" : "无法迁移数据"
        alert.informativeText = success ? "新存储位置已生效。" : "原存储位置保持不变。请选择没有同名数据库的可写文件夹，并检查剩余空间。"
        alert.runModal()
    }

    @objc private func categoryChanged() {
        window?.makeFirstResponder(nil)
        shortcutRecorder.cancelRecording()
        let category = Category(rawValue: categoryControl.selectedSegment) ?? .panel
        if category == .capture && !sections.contains(where: { $0.0 == .capture }) { addCaptureSections() }
        // Reattach only the active category so hidden cards cannot affect layout or focus.
        NSLayoutConstraint.deactivate(sectionWidthConstraints)
        sectionWidthConstraints.removeAll()
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (sectionCategory, mode, section) in sections
            where sectionCategory == category && (mode == nil || mode == AppSettings.shared.panelDisplayMode) {
            stack.addArrangedSubview(section)
            sectionWidthConstraints.append(section.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Theme.pageInset))
        }
        NSLayoutConstraint.activate(sectionWidthConstraints)
        layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        refreshTheme()
        focusCategory()
        Theme.reveal(scroll)
    }

    private func addSection(_ title: String, symbol: String, category: Category, mode: PanelDisplayMode? = nil, detail: String, content: (SettingsSectionView) -> Void) {
        let section = SettingsSectionView(title: title, symbol: symbol, detail: detail)
        section.translatesAutoresizingMaskIntoConstraints = false
        sections.append((category, mode, section))
        content(section)
    }

    private func valueRow(_ title: String, control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.textColor = Theme.textPrimary
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [label, spacer, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 8
        return row
    }

    private func dimensionControl(
        field: NSTextField,
        stepper: NSStepper,
        label: String,
        minimum: Double,
        maximum: Double,
        fieldAction: Selector,
        stepperAction: Selector
    ) -> NSView {
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.controlSize = .large
        field.alignment = .right
        field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel(label)
        field.setAccessibilityHelp("输入 \(Int(minimum)) 到 \(Int(maximum)) 之间的整数点数")
        field.target = self
        field.action = fieldAction
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 76).isActive = true

        let unit = NSTextField(labelWithString: "pt")
        unit.font = .systemFont(ofSize: 12)
        unit.textColor = Theme.textSecondary

        stepper.minValue = minimum
        stepper.maxValue = maximum
        stepper.increment = 10
        stepper.valueWraps = false
        stepper.controlSize = .large
        stepper.setAccessibilityLabel("微调\(label)")
        stepper.target = self
        stepper.action = stepperAction

        let control = NSStackView(views: [field, unit, stepper])
        control.orientation = .horizontal
        control.alignment = .centerY
        control.spacing = 5
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    private func delayControl(field: NSTextField, stepper: NSStepper, label: String,
                              fieldAction: Selector, stepperAction: Selector) -> NSView {
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.controlSize = .large
        field.alignment = .right
        field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel(label)
        field.setAccessibilityHelp("输入 0.00 到 10.00 秒，最多两位小数；0 表示立即")
        field.target = self
        field.action = fieldAction
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 68).isActive = true

        let unit = NSTextField(labelWithString: "秒")
        unit.font = .systemFont(ofSize: 12)
        unit.textColor = Theme.textSecondary
        stepper.minValue = AppSettings.minimumPanelDelay
        stepper.maxValue = AppSettings.maximumPanelDelay
        stepper.increment = 0.05
        stepper.valueWraps = false
        stepper.controlSize = .large
        stepper.setAccessibilityLabel("微调\(label)")
        stepper.target = self
        stepper.action = stepperAction

        let control = NSStackView(views: [field, unit, stepper])
        control.orientation = .horizontal
        control.alignment = .centerY
        control.spacing = 5
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    @objc private func themeChanged(_ sender: NSButton) {
        guard ThemeStyle.allCases.indices.contains(sender.tag) else { return }
        AppSettings.shared.themeStyle = ThemeStyle.allCases[sender.tag]
        updateThemeSelection()
        NotificationCenter.default.post(name: .themeChanged, object: nil)
    }

    private func updateThemeSelection() {
        for (style, button) in zip(ThemeStyle.allCases, themeButtons) {
            let selected = style == AppSettings.shared.themeStyle
            button.image = style.swatch(selected: selected)
            button.setAccessibilityValue(selected ? "已选中" : "未选中")
            button.contentTintColor = selected ? Theme.accent : Theme.textPrimary
        }
    }

    func refresh() {
        updateThemeSelection()
        let settings = AppSettings.shared
        let shortcut = settings.clipboardShortcut
        shortcutRecorder.cancelRecording()
        clipboardFeatureSwitch.state = settings.clipboardFeatureEnabled ? .on : .off
        shortcutEnabled.state = shortcut.enabled ? .on : .off
        shortcutRecorder.shortcut = shortcut
        pauseSwitch.state = settings.clipboardPaused ? .on : .off
        updateSwitch.state = AppUpdater.shared.automaticallyChecks ? .on : .off
        launchSwitch.state = SMAppService.mainApp.status == .enabled ? .on : .off
        topRevealSwitch.state = settings.topRevealEnabled ? .on : .off
        displayModePopup.selectItem(at: settings.panelDisplayMode.rawValue)
        fixedPositionPopup.selectItem(at: settings.fixedPosition.rawValue)
        autoHideSwitch.state = settings.topAutoHide ? .on : .off
        revealPositionPopup.selectItem(at: settings.revealPosition.rawValue)
        revealWidthPopup.selectItem(at: revealWidths.firstIndex(of: settings.topRevealWidth) ?? 1)
        updateDelayControl(field: hideDelayField, stepper: hideDelayStepper, value: settings.topHideDelay)
        updateDelayControl(field: revealDelayField, stepper: revealDelayStepper, value: settings.topRevealDelay)
        fullscreenGuardSwitch.state = settings.fullscreenRevealGuard ? .on : .off
        updateNotePanelDimensionControls()
        updateHoverControls()
        intervalPopup.selectItem(at: intervalValues.firstIndex(of: settings.pollInterval) ?? 1)
        historyLimitPopup.selectItem(at: historyLimitValues.firstIndex(of: settings.historyLimit) ?? 4)
        updateClipboardControls()
        showShortcutStatus()
    }

    private func updateClipboardControls() {
        let enabled = AppSettings.shared.clipboardFeatureEnabled
        for control in [shortcutEnabled, shortcutRecorder, applyShortcutButton,
                        resetShortcutButton, pauseSwitch, intervalPopup, historyLimitPopup, clearHistoryButton] {
            control.isEnabled = enabled
        }
        shortcutMessage.alphaValue = enabled ? 1 : 0.55
    }

    @objc private func clipboardFeatureChanged() {
        AppSettings.shared.clipboardFeatureEnabled = clipboardFeatureSwitch.state == .on
        updateClipboardControls()
        showShortcutStatus()
        NotificationCenter.default.post(name: .featureSettingsChanged, object: nil)
    }

    private func showShortcutStatus() {
        let hotKey = ClipboardHotKey.shared
        let saved = AppSettings.shared.clipboardShortcut
        shortcutRecorder.hasPendingChange = shortcutRecorder.shortcut.keyCode != saved.keyCode ||
            shortcutRecorder.shortcut.modifiers != saved.modifiers
        shortcutMessage.textColor = Theme.textSecondary
        if !AppSettings.shared.clipboardFeatureEnabled {
            shortcutMessage.stringValue = "剪贴板功能已关闭"
            return
        }
        if shortcutRecorder.isRecording {
            shortcutMessage.stringValue = "请按快捷键… 原快捷键已暂停；单独按 Esc 或再次点击取消。"
        } else {
            let current = hotKey.activeShortcut.map { "当前：\($0.displayName)" } ??
                (saved.enabled ? "当前未注册快捷键" : "快捷键已关闭，仍可通过菜单栏打开。")
            let pending = shortcutRecorder.hasPendingChange ? " · 待应用：\(shortcutRecorder.shortcut.displayName)" : ""
            shortcutMessage.stringValue = current + pending
            if let error = hotKey.errorMessage {
                shortcutMessage.stringValue += "\n" + error
                shortcutMessage.textColor = .systemRed
            } else if shortcutRecorder.hasPendingChange {
                shortcutMessage.stringValue += "\n点击“应用”保存；录制本身不会修改设置。"
            }
        }
    }

    @objc private func shortcutToggled() {
        // 启用开关只切换已保存的键；待应用的录制仍需明确点击“应用”。
        var shortcut = AppSettings.shared.clipboardShortcut
        shortcut.enabled = shortcutEnabled.state == .on
        saveShortcut(shortcut, keepPending: true)
    }

    @objc private func applyShortcut() {
        var shortcut = shortcutRecorder.shortcut
        shortcut.enabled = shortcutEnabled.state == .on
        saveShortcut(shortcut)
    }

    private func saveShortcut(_ shortcut: ClipboardShortcut, keepPending: Bool = false) {
        shortcutRecorder.cancelRecording()
        if ClipboardHotKey.shared.apply(shortcut, checkCaptureKeys: true) {
            AppSettings.shared.clipboardShortcut = shortcut
            if !keepPending { shortcutRecorder.shortcut = shortcut }
        }
        shortcutEnabled.state = AppSettings.shared.clipboardShortcut.enabled ? .on : .off
        showShortcutStatus()
        onShortcutChange?()
    }

    @objc private func resetShortcut() { saveShortcut(.defaultValue) }
    @objc private func backClicked() {
        shortcutRecorder.cancelRecording()
        onBack?()
    }

    @objc private func pauseChanged() {
        let paused = pauseSwitch.state == .on
        AppSettings.shared.clipboardPaused = paused
        ClipboardMonitor.shared?.setPaused(paused)
    }

    @objc private func intervalChanged() {
        let value = intervalValues[intervalPopup.indexOfSelectedItem]
        AppSettings.shared.pollInterval = value
        ClipboardMonitor.shared?.setPollInterval(value)
    }

    @objc private func historyLimitChanged() {
        let value = historyLimitValues[historyLimitPopup.indexOfSelectedItem]
        AppSettings.shared.historyLimit = value
        if RustCore.shared.trimHistory(to: value) { onHistoryLimitChange?() }
    }

    @objc private func openReleaseNotes() {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "ReleaseNotesURL") as? String,
              let url = URL(string: value) else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func updateChecksChanged() {
        AppUpdater.shared.automaticallyChecks = updateSwitch.state == .on
    }

    @objc private func openLoginSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    @objc private func createDesktopShortcut() {
        guard desktopShortcutButton.isEnabled else { return }
        desktopShortcutButton.isEnabled = false
        desktopShortcutStatus.isHidden = false
        desktopShortcutStatus.stringValue = "正在创建桌面快捷方式…"
        let appURL = Bundle.main.bundleURL
        Task { @MainActor [weak self] in
            let message = await Task.detached(priority: .utility) {
                Self.writeDesktopShortcut(app: appURL)
            }.value
            guard let self else { return }
            self.desktopShortcutButton.isEnabled = true
            self.desktopShortcutStatus.stringValue = message
            NSAccessibility.post(element: self.desktopShortcutStatus, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    // Filesystem and bookmark work may wait on desktop access or cloud storage.
    // Keep it off the UI thread and never present a modal alert behind the floating panel.
    nonisolated private static func writeDesktopShortcut(app: URL) -> String {
        do {
            guard app.pathExtension == "app" else {
                throw NSError(domain: "ClipboardNotes", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "请从打包后的 note-todo.app 运行，再创建快捷方式。"])
            }
            let manager = FileManager.default
            let desktop = try manager.url(for: .desktopDirectory, in: .userDomainMask,
                                          appropriateFor: nil, create: true)
            try DesktopShortcut.create(app: app, in: desktop)
            return "桌面快捷方式已创建，双击桌面的 note-todo 替身即可打开应用。"
        } catch {
            return "无法创建桌面快捷方式。请检查桌面写入权限或同名文件，已有文件不会被覆盖。\n" + error.localizedDescription
        }
    }

    @objc private func launchChanged() {
        do {
            if launchSwitch.state == .on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            AppSettings.shared.launchAtLogin = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval {
                let alert = NSAlert()
                alert.messageText = "请在系统设置中允许登录启动"
                alert.informativeText = "打开“系统登录项设置”，允许 note-todo 后即可生效。"
                alert.runModal()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法修改登录启动项"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refresh()
    }

    private func updateHoverControls() {
        let active = AppSettings.shared.edgeRevealActive
        autoHideSwitch.isEnabled = active
        revealWidthPopup.isEnabled = active
        hideDelayField.isEnabled = active && AppSettings.shared.topAutoHide
        hideDelayStepper.isEnabled = hideDelayField.isEnabled
        revealDelayField.isEnabled = active
        revealDelayStepper.isEnabled = active
        fullscreenGuardSwitch.isEnabled = active
    }

    func updateNotePanelDimensionControls() {
        let settings = AppSettings.shared
        notePanelWidthField.stringValue = String(Int(settings.notePanelWidth))
        notePanelWidthStepper.doubleValue = settings.notePanelWidth
        notePanelHeightField.stringValue = String(Int(settings.notePanelHeight))
        notePanelHeightStepper.doubleValue = settings.notePanelHeight
        updateNotePanelSizePresetSelection()
    }

    private func updateNotePanelSizePresetSelection() {
        let settings = AppSettings.shared
        let width = settings.notePanelWidth
        let height = settings.notePanelHeight
        if let index = notePanelSizePresets.firstIndex(where: {
            $0.width == width && $0.height == height
        }) {
            notePanelSizePresetControl.selectedSegment = index
            let preset = notePanelSizePresets[index]
            notePanelSizePresetHint.stringValue = "\(preset.title)：\(Int(width)) × \(Int(height)) pt"
        } else {
            notePanelSizePresetControl.selectedSegment = -1
            notePanelSizePresetHint.stringValue = "自定义：\(Int(width)) × \(Int(height)) pt"
        }
    }

    private func setNotePanelWidth(_ requestedWidth: Double, updateField: Bool = true) {
        let settings = AppSettings.shared
        let oldWidth = settings.notePanelWidth
        settings.notePanelWidth = requestedWidth
        if updateField {
            updateNotePanelDimensionControls()
        } else {
            notePanelWidthStepper.doubleValue = settings.notePanelWidth
            updateNotePanelSizePresetSelection()
        }
        guard settings.notePanelWidth != oldWidth else { return }
        notifyPanelSizeChanged()
    }

    private func setNotePanelHeight(_ requestedHeight: Double, updateField: Bool = true) {
        let settings = AppSettings.shared
        let oldHeight = settings.notePanelHeight
        settings.notePanelHeight = requestedHeight
        if updateField {
            updateNotePanelDimensionControls()
        } else {
            notePanelHeightStepper.doubleValue = settings.notePanelHeight
            updateNotePanelSizePresetSelection()
        }
        guard settings.notePanelHeight != oldHeight else { return }
        notifyPanelSizeChanged()
    }

    @objc private func notePanelWidthFieldChanged() {
        guard let width = Int(notePanelWidthField.stringValue.trimmingCharacters(in: .whitespaces)) else {
            updateNotePanelDimensionControls()
            return
        }
        setNotePanelWidth(Double(width))
    }

    @objc private func notePanelHeightFieldChanged() {
        guard let height = Int(notePanelHeightField.stringValue.trimmingCharacters(in: .whitespaces)) else {
            updateNotePanelDimensionControls()
            return
        }
        setNotePanelHeight(Double(height))
    }

    @objc private func notePanelWidthStepperChanged() {
        setNotePanelWidth(notePanelWidthStepper.doubleValue)
    }

    @objc private func notePanelHeightStepperChanged() {
        setNotePanelHeight(notePanelHeightStepper.doubleValue)
    }

    @objc private func notePanelSizePresetChanged() {
        let index = notePanelSizePresetControl.selectedSegment
        guard notePanelSizePresets.indices.contains(index) else { return }
        let preset = notePanelSizePresets[index]
        let settings = AppSettings.shared
        let didChange = settings.notePanelWidth != preset.width || settings.notePanelHeight != preset.height
        settings.notePanelWidth = preset.width
        settings.notePanelHeight = preset.height
        updateNotePanelDimensionControls()
        if didChange {
            notifyPanelSizeChanged()
        }
    }

    private func notifyPanelSizeChanged() {
        NotificationCenter.default.post(name: .notePanelSizeSettingChanged, object: nil)
        onPanelSizeChange?()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === notePanelWidthField {
            notePanelWidthFieldChanged()
        } else if field === notePanelHeightField {
            notePanelHeightFieldChanged()
        } else if field === revealDelayField {
            revealDelayFieldChanged()
        } else if field === hideDelayField {
            hideDelayFieldChanged()
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
              let value = Int(field.stringValue.trimmingCharacters(in: .whitespaces)) else { return }

        if field === notePanelWidthField,
           (AppSettings.minimumNotePanelWidth...AppSettings.maximumNotePanelWidth).contains(Double(value)) {
            setNotePanelWidth(Double(value), updateField: false)
        } else if field === notePanelHeightField,
                  (AppSettings.minimumNotePanelHeight...AppSettings.maximumNotePanelHeight).contains(Double(value)) {
            setNotePanelHeight(Double(value), updateField: false)
        }
    }

    @objc private func hoverOptionsChanged() {
        AppSettings.shared.revealPosition = RevealPosition(rawValue: revealPositionPopup.indexOfSelectedItem) ?? .top
        AppSettings.shared.topAutoHide = autoHideSwitch.state == .on
        AppSettings.shared.topRevealWidth = revealWidths[revealWidthPopup.indexOfSelectedItem]
        AppSettings.shared.fullscreenRevealGuard = fullscreenGuardSwitch.state == .on
        updateHoverControls()
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    private func updateDelayControl(field: NSTextField, stepper: NSStepper, value: Double) {
        field.stringValue = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        stepper.doubleValue = value
    }

    private func delayValue(in field: NSTextField) -> Double? {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^[+-]?(?:[0-9]+(?:\.[0-9]{0,2})?|\.[0-9]{1,2})$"#, options: .regularExpression) != nil,
              let value = Double(text), value.isFinite else { return nil }
        return value
    }

    @objc private func revealDelayFieldChanged() {
        if let value = delayValue(in: revealDelayField) {
            AppSettings.shared.topRevealDelay = value
            NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
        }
        updateDelayControl(field: revealDelayField, stepper: revealDelayStepper, value: AppSettings.shared.topRevealDelay)
    }

    @objc private func hideDelayFieldChanged() {
        if let value = delayValue(in: hideDelayField) {
            AppSettings.shared.topHideDelay = value
            NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
        }
        updateDelayControl(field: hideDelayField, stepper: hideDelayStepper, value: AppSettings.shared.topHideDelay)
    }

    @objc private func revealDelayStepperChanged() {
        AppSettings.shared.topRevealDelay = (revealDelayStepper.doubleValue * 100).rounded() / 100
        updateDelayControl(field: revealDelayField, stepper: revealDelayStepper, value: AppSettings.shared.topRevealDelay)
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    @objc private func hideDelayStepperChanged() {
        AppSettings.shared.topHideDelay = (hideDelayStepper.doubleValue * 100).rounded() / 100
        updateDelayControl(field: hideDelayField, stepper: hideDelayStepper, value: AppSettings.shared.topHideDelay)
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    @objc private func displayModeChanged() {
        AppSettings.shared.panelDisplayMode = PanelDisplayMode(rawValue: displayModePopup.indexOfSelectedItem) ?? .edge
        updateHoverControls()
        categoryChanged()
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    @objc private func fixedPositionChanged() {
        AppSettings.shared.fixedPosition = RevealPosition(rawValue: fixedPositionPopup.indexOfSelectedItem) ?? .center
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    @objc private func topRevealChanged() {
        let enabled = topRevealSwitch.state == .on
        AppSettings.shared.topRevealEnabled = enabled
        updateHoverControls()
        NotificationCenter.default.post(name: .topRevealSettingChanged, object: nil)
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = "清空剪贴板历史？"
        alert.informativeText = "将删除未收藏的历史记录，此操作无法撤销。便签不受影响。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "清空历史")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        if onClearHistory?() != true {
            let error = NSAlert()
            error.messageText = "清空失败，请稍后重试"
            error.runModal()
        }
    }
}

/// 本地事件监视器只在录制期间存在，先于菜单快捷键和面板的 Esc 处理。
@MainActor
final class ShortcutRecorder: NSButton {
    var onChange: (() -> Void)?
    var recordsEscape = false
    var compact = false { didSet { updateTitle() } }
    var shortcut = ClipboardShortcut.defaultValue { didSet { updateTitle() } }
    var hasPendingChange = false { didSet { updateTitle() } }
    private(set) var isRecording = false
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        bezelStyle = .rounded
        target = self
        action = #selector(toggleRecording)
        focusRingType = .exterior
        setAccessibilityLabel("录制全局快捷键")
        setAccessibilityHelp("按空格或 Return 开始录制；按所需快捷键，单独按 Esc 取消。录制后点击应用保存。")
        updateTitle()
    }

    override var acceptsFirstResponder: Bool { true }

    private func updateTitle() {
        let cancel = recordsEscape ? "再次点按取消" : "Esc 取消"
        if compact {
            title = isRecording ? "请按键…" : shortcut.displayName
            toolTip = isRecording ? cancel : shortcut.displayName + " · 点击录制"
        } else {
            title = isRecording ? "请按快捷键…（Esc 取消）" :
                "\(shortcut.displayName) · \(hasPendingChange ? "待应用" : "点击录制")"
        }
        setAccessibilityValue(isRecording ? "正在录制，" + cancel : title)
    }

    @objc private func toggleRecording() {
        if isRecording { cancelRecording() } else { beginRecording() }
    }

    func beginRecording() {
        guard !isRecording, isEnabled, !isHiddenOrHasHiddenAncestor,
              let window, window.isKeyWindow,
              window.makeFirstResponder(self) else { return }
        guard ClipboardHotKey.pauseForRecording() else {
            onChange?()
            return
        }
        isRecording = true
        updateTitle()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                return self.processRecordingEvent(event) == nil
            }
            return consumed ? nil : event
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didMiniaturizeNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelRecording() }
            })
        }
        for name in [NSApplication.didResignActiveNotification, NSApplication.didHideNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancelRecording() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.window?.isVisible != true { self?.cancelRecording() }
            }
        })
        onChange?()
    }

    /// 返回 nil 仅表示录制中的 keyDown 已被消费；鼠标事件仍正常分发。
    func processRecordingEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecording else { return event }
        guard let window, event.window === window, window.isKeyWindow,
              window.firstResponder === self, !isHiddenOrHasHiddenAncestor else {
            cancelRecording()
            return event
        }
        if event.type != .keyDown {
            if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type),
               !bounds.contains(convert(event.locationInWindow, from: nil)) {
                cancelRecording()
            }
            return event
        }
        // 按住启动录制的 Space/Return 时，重复事件不应成为新快捷键。
        guard !event.isARepeat else { return nil }
        guard let candidate = ClipboardShortcut(event: event, enabled: shortcut.enabled) else { return nil }
        if !recordsEscape, candidate.keyCode == 53, candidate.modifiers == 0 {
            cancelRecording()
        } else {
            shortcut = candidate
            cancelRecording()
        }
        return nil
    }

    func cancelRecording() {
        guard isRecording else { return }
        isRecording = false
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        ClipboardHotKey.resumeAfterRecording()
        updateTitle()
        onChange?()
    }

    override func keyDown(with event: NSEvent) {
        if isRecording {
            _ = processRecordingEvent(event)
        } else if !event.isARepeat, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  [36, 49, 76].contains(event.keyCode) {
            beginRecording()
        } else {
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if isRecording { cancelRecording() } else { super.cancelOperation(sender) }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { cancelRecording() }
        return resigned
    }

    override func viewDidHide() {
        cancelRecording()
        super.viewDidHide()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { cancelRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        // AppKit 视图在主线程释放；弱捕获的监视器和通知不延长控件生命周期。
        MainActor.assumeIsolated {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            if isRecording { ClipboardHotKey.resumeAfterRecording() }
        }
    }
}

private final class SettingsSectionView: NSView {
    private let header = NSStackView()
    private let heading = NSStackView()
    private let rows = NSStackView()

    init(title: String, symbol: String, detail: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = Theme.textPrimary
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let detailLabel = NSTextField(wrappingLabelWithString: detail)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = Theme.textTertiary
        detailLabel.maximumNumberOfLines = 0
        detailLabel.lineBreakMode = .byCharWrapping
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = .white
        icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        let tile = NSView()
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.cornerCurve = .continuous
        tile.addSubview(icon)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor).isActive = true
        icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor).isActive = true
        let colors: [String: NSColor] = [
            "cursorarrow.motionlines": .systemIndigo, "arrow.up.to.line": .systemTeal,
            "arrow.up.left.and.arrow.down.right": .systemOrange, "paintpalette": .systemPink,
            "keyboard": .systemIndigo, "clock": .systemOrange, "power": .systemGreen,
            "externaldrive": .systemGray, "square.and.arrow.down": .systemTeal
        ]
        tile.layer?.setThemeBackground(colors[symbol] ?? .systemBlue)
        tile.widthAnchor.constraint(equalToConstant: 30).isActive = true
        tile.heightAnchor.constraint(equalToConstant: 30).isActive = true
        heading.addArrangedSubview(titleLabel)
        heading.addArrangedSubview(detailLabel)
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 2
        detailLabel.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 10
        header.addArrangedSubview(tile)
        header.addArrangedSubview(heading)
        heading.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.translatesAutoresizingMaskIntoConstraints = false
        Theme.styleCard(self)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 5
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)
        addSubview(rows)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 13),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            rows.topAnchor.constraint(equalTo: header.bottomAnchor),
            rows.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    func setAccessory(_ control: NSControl) {
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        header.addArrangedSubview(control)
        if let toggle = control as? SettingsSwitch {
            heading.addGestureRecognizer(NSClickGestureRecognizer(target: toggle,
                                                                  action: #selector(SettingsSwitch.toggleFromLabel)))
        }
        control.trailingAnchor.constraint(equalTo: header.trailingAnchor).isActive = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addRow(_ control: SettingsSwitch) {
        let row = NSView()
        for item in [control.rowLabel, control] {
            item.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(item)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(equalToConstant: 34),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.rowLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            control.rowLabel.trailingAnchor.constraint(equalTo: control.leadingAnchor, constant: -8),
            control.rowLabel.topAnchor.constraint(equalTo: row.topAnchor),
            control.rowLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ])
        addRow(row)
    }

    func addRow(_ row: NSView) {
        if rows.arrangedSubviews.isEmpty {
            let line = NSBox()
            line.boxType = .separator
            rows.addArrangedSubview(line)
            line.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            rows.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 0, right: 0)
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }
}

private final class SettingsSwitch: NSSwitch {
    let rowLabel = NSButton()

    init(title: String) {
        super.init(frame: .zero)
        setAccessibilityLabel(title)
        identifier = NSUserInterfaceItemIdentifier(title)
        rowLabel.title = title
        rowLabel.isBordered = false
        rowLabel.contentTintColor = Theme.textPrimary
        rowLabel.alignment = .left
        rowLabel.font = .systemFont(ofSize: 13, weight: .medium)
        rowLabel.refusesFirstResponder = true
        rowLabel.setAccessibilityElement(false)
        rowLabel.target = self
        rowLabel.action = #selector(toggleFromLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet { rowLabel.isEnabled = isEnabled }
    }

    @objc func toggleFromLabel() {
        if isEnabled { performClick(nil) }
    }
}

private final class SettingsStackView: NSStackView {
    override var isFlipped: Bool { true }
}
