import AppKit
import ImageIO
import UniformTypeIdentifiers
import ScreenCaptureKit

@MainActor final class CaptureSession {
    static let shared = CaptureSession()
    enum Mode { case area, window, screen, text, pin, scroll }

    private(set) var isActive = false
    var onCopy: ((CGImage) -> Bool)?
    var onText: ((CGImage) -> Void)?
    var onShowText: ((String) -> Void)?
    var onCopyText: ((String) -> Bool)?
    var onActivity: ((Bool) -> Void)?

    private let makeSource: (NSScreen) -> any CaptureSource
    private var source: (any CaptureSource)?
    private var screen: NSScreen?
    private var mode: Mode = .area
    private var panel: CapturePanel?
    private var guide: CapturePanel?
    private var pins: [ObjectIdentifier: CapturePanel] = [:]
    private var editingPin: CapturePanel?
    private var operation: Task<Void, Never>?
    private var stream: Task<Void, Never>?
    private var stitch: CaptureStitch?
    private var scrollRegion: CaptureRegion?
    private var saving = false
    private var hasFrame = false
    private var displayObserver: NSObjectProtocol?

    init(makeSource: @escaping (NSScreen) -> any CaptureSource = { CaptureScreenSource(screen: $0) }) {
        self.makeSource = makeSource
    }

    private func begin() -> NSScreen? {
        guard !isActive else { return nil }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else {
            return nil
        }
        self.screen = screen
        isActive = true
        onActivity?(true)
        return screen
    }

    func start(_ mode: Mode) {
        guard let screen = begin() else { return }
        let source = makeSource(screen)
        self.source = source
        self.mode = mode
        let originalFrame = screen.frame, originalScale = screen.backingScaleFactor
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.source != nil, !self.saving else { return }
                let unchanged = NSScreen.screens.contains {
                    $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber == number &&
                        $0.frame == originalFrame && $0.backingScaleFactor == originalScale
                }
                guard !unchanged else { return }
                if self.hasFrame { self.perform(.finish) }
                else { self.fail(CaptureError.changed) }
            }
        }
        operation = Task { [self] in
            do {
                let (image, targets) = try await source.desktop()
                try Task.checkCancellation()
                let view = CaptureOverlay(image: image, mode: mode, targets: targets, screen: screen)
                view.action = { [weak self] in self?.perform($0) }
                view.chooseWindow = { [weak self] in self?.captureWindow($0) }
                present(CapturePanel(frame: screen.frame, view: view, overlay: true))
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    func pinClipboard(_ board: NSPasteboard) {
        guard !isActive, let display = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main else { return }
        guard let image = CapturePin.clipboardImage(board, ratio: display.backingScaleFactor) else {
            notice("无法贴到桌面", detail: "请复制一张不超过 1600 万像素的图片，或一段较短的文字。")
            return
        }
        pin(image, screen: display, source: nil)
    }

    func show(_ image: CGImage) {
        guard let screen = begin() else { return }
        preview(image, on: screen)
    }

    private func present(_ newPanel: CapturePanel) {
        panel?.close()
        panel = newPanel
        // Keep the preview and its copy button above the quick clipboard panel.
        if newPanel.contentView is CaptureViewer { newPanel.level = .screenSaver }
        newPanel.handleKey = { [weak self] action in self?.perform(action) }
        newPanel.makeKeyAndOrderFront(nil)
    }

    private func stopCapture() {
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
        displayObserver = nil
        stream?.cancel()
        stream = nil
        guide?.close()
        guide = nil
        source = nil
        scrollRegion = nil
        stitch = nil
        hasFrame = false
    }

    private func end() {
        guard isActive else { return }
        panel?.textSelection?.stop()
        operation?.cancel()
        operation = nil
        stopCapture()
        panel?.close()
        // AppKit may keep the previous key panel around. Detach its image tree now.
        panel?.contentView = nil
        panel = nil
        editingPin?.makeKeyAndOrderFront(nil)
        editingPin = nil
        screen = nil
        isActive = false
        onActivity?(false)
    }

    private func captureWindow(_ target: CaptureTarget) {
        guard let source, let screen else { return }
        let requestedMode = mode
        let location = target.rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        panel?.close()
        panel = nil
        operation = Task {
            do {
                let image = try await source.window(target.id)
                try Task.checkCancellation()
                if requestedMode == .text {
                    end()
                    onText?(image)
                } else if requestedMode == .pin {
                    end()
                    pin(image, screen: screen, source: location)
                } else {
                    preview(image, on: screen, source: location)
                }
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func preview(_ image: CGImage, on screen: NSScreen, source: CGRect? = nil, editing: Bool = false) {
        stopCapture()
        let pin = editingPin?.contentView as? CapturePin
        let view = CaptureViewer(image: pin?.history?.image ?? image, screen: screen, sourceFrame: source, editing: editing,
                                 updatingPin: pin != nil, borderless: pin?.borderless ?? false, history: pin?.history) { [weak self] in self?.perform($0) }
        let window = CapturePanel(frame: view.anchor ?? positioned(view.frame.size, on: screen), view: view)
        window.isMovableByWindowBackground = true
        present(window)
    }

    private func positioned(_ size: CGSize, on screen: NSScreen) -> CGRect {
        let safe = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let center = CGPoint(x: safe.midX, y: safe.midY)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height).captureClamped(to: safe).integral
    }

    private func perform(_ action: CaptureAction) {
        guard isActive, !saving, let screen else { return }
        if let text = panel?.textSelection {
            switch action {
            case .copy: text.copy(nil); return
            case .close, .selectText: text.stop(); return
            case .zoomIn, .zoomOut, .fit: break
            case .text:
                guard let value = text.page?.text(), let onShowText else { return }
                end()
                onShowText(value)
                return
            default: return
            }
        }
        if action == .close { end(); return }
        if let hud = panel?.contentView as? CaptureScrollHUD {
            scrollAction(action, hud: hud, screen: screen)
            return
        }
        let overlay = panel?.contentView as? CaptureOverlay
        let viewer = panel?.contentView as? CaptureViewer
        if let overlay, overlay.selection == nil {
            let intent: Mode? = switch action {
            case .text: .text
            case .pin: .pin
            case .scroll: .scroll
            default: nil
            }
            if let intent {
                mode = intent
                overlay.selectMode(intent)
                return
            }
        }
        switch action {
        case .selectText:
            let select: CaptureText
            let invoke: (CaptureAction) -> Void = { [weak self] in self?.perform($0) }
            if let overlay, let rect = overlay.selection, let crop = overlay.selectedImage(borrowing: true) {
                select = CaptureText(crop, over: overlay, rect: rect, replacing: overlay.bar, invoke: invoke)
            } else if let viewer, let output = viewer.canvas.output() {
                select = CaptureText(output, over: viewer.canvas, rect: viewer.canvas.bounds,
                                     replacing: viewer.actionDock, invoke: invoke)
                viewer.textSelection = select
            } else { return }
            panel?.textSelection = select
            select.write = onCopyText
            return
        case .annotate:
            if editingPin != nil { perform(.apply) }
            else if let viewer { viewer.toggleTools() }
            else if let overlay, let crop = overlay.selectedImage() {
                preview(crop, on: screen, source: overlay.region?.screenRect(on: screen), editing: true)
            }
            return
        case .pencil, .marker, .mosaic, .redo, .undo:
            viewer?.choose(action)
            return
        case .screen, .window, .area:
            guard let overlay else { return }
            mode = action == .screen ? .screen : (action == .window ? .window : .area)
            overlay.selectMode(mode)
            return
        case .scroll:
            if let overlay { beginScroll(overlay, screen: screen) }
            return
        case .zoomIn, .zoomOut, .fit:
            viewer?.zoom(action == .fit ? 0 : (action == .zoomIn ? 1.25 : 0.8))
            return
        default: break
        }
        guard let image = overlay?.selectedImage() ?? viewer?.canvas.output() else {
            if viewer != nil { notice("无法生成标注图片", detail: "请稍后重试，或缩小截图范围。") }
            return
        }
        switch action {
        case .copy:
            if onCopy?(image) == true { end() } else { copyFailed() }
        case .save: save(image)
        case .pin, .apply:
            if let pin = editingPin?.contentView as? CapturePin {
                pin.replaceImage(image, history: viewer?.canvas.history)
                end()
                return
            }
            let location = overlay?.region.map { $0.screenRect(on: screen) } ?? viewer?.sourceFrame
            end()
            pin(image, screen: screen, source: location, history: viewer?.canvas.history)
        case .text:
            end()
            onText?(image)
        default: break
        }
    }

    private func pin(_ image: CGImage, screen: NSScreen, source: CGRect?, history: CaptureHistory? = nil) {
        let view = CapturePin(image: image, screen: screen, source: source)
        if let history { view.replaceImage(image, history: history) }
        let pinned = CapturePanel(frame: view.frame, view: view)
        let id = ObjectIdentifier(pinned)
        pinned.handleKey = { [weak self, weak pinned, weak view] action in
            guard let self, let pinned, let view else { return }
            switch action {
            case .close:
                pinned.close()
                self.pins[id] = nil
            case .annotate:
                guard let screen = self.begin() else { return }
                self.editingPin = pinned
                let location = view.imageRect.offsetBy(dx: pinned.frame.minX, dy: pinned.frame.minY)
                let display = pinned.screen ?? screen
                pinned.orderOut(nil)
                self.screen = display
                self.preview(view.image, on: display, source: location, editing: true)
            case .copy:
                if self.onCopy?(view.image) != true { self.copyFailed() }
            case .text: self.onText?(view.image)
            case .save: self.savePin(view.image, in: pinned)
            case .zoomIn: view.zoom(1.25)
            case .zoomOut: view.zoom(0.8)
            case .fit: view.zoom(0)
            default: break
            }
        }
        pins[id] = pinned
        pinned.makeKeyAndOrderFront(nil)
    }

    private func beginScroll(_ overlay: CaptureOverlay, screen: NSScreen) {
        guard let rect = overlay.selection, let region = overlay.region else { return }
        guard region.pixels.width >= 16, region.pixels.height >= 16,
              region.pixels.width * region.pixels.height <= 16_000_000 else {
            notice("请调整长截图选区", detail: "宽高至少为 16 像素，面积不超过 1600 万像素。")
            return
        }
        let guideView = CaptureGuide(region: rect, frame: CGRect(origin: .zero, size: screen.frame.size))
        let guide = CapturePanel(frame: screen.frame, view: guideView, overlay: true)
        guide.ignoresMouseEvents = true
        guide.orderFrontRegardless()
        self.guide = guide
        let hud = CaptureScrollHUD { [weak self] in self?.perform($0) }
        let safe = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let w = hud.frame.width
        let x = global.maxX + w + 12 <= safe.maxX ? global.maxX + 12 :
            (global.minX - w - 12 >= safe.minX ? global.minX - w - 12 : safe.maxX - w)
        let origin = CGPoint(x: x, y: global.maxY - hud.frame.height)
        let hudPanel = CapturePanel(frame: CGRect(origin: origin, size: hud.frame.size).captureClamped(to: safe), view: hud)
        hudPanel.level = NSWindow.Level(rawValue: guide.level.rawValue + 1)
        hudPanel.isMovableByWindowBackground = true
        present(hudPanel)
        // Submit both panels before asking ScreenCaptureKit for their window IDs.
        guide.displayIfNeeded()
        hudPanel.displayIfNeeded()
        CATransaction.flush()
        scrollRegion = region
        stitch = CaptureStitch()
        startStream(hud)
    }

    private func startStream(_ hud: CaptureScrollHUD) {
        guard let source, let region = scrollRegion, let stitch, stream == nil else { return }
        hud.setPaused(false, message: "正在获取选区画面…")
        stream = Task {
            do {
                guard let guide, let panel = hud.window,
                      let guideID = CGWindowID(exactly: guide.windowNumber),
                      let panelID = CGWindowID(exactly: panel.windowNumber)
                else { throw CaptureError.exclusion }
                try await source.scroll(region, excluding: [guideID, panelID]) { frame in
                    try Task.checkCancellation()
                    let update = try await stitch.append(frame)
                    try Task.checkCancellation()
                    self.hasFrame = true
                    hud.update(update, width: frame.width)
                    if update.rows == -2 {
                        self.pause(hud, message: "已达长图上限，可撤回或完成", allowResume: false)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if hasFrame { pause(hud, message: "采集中断，已保留成功部分") }
                else { fail(error) }
            }
        }
    }

    private func pause(_ hud: CaptureScrollHUD, message: String, allowResume: Bool = true) {
        stream?.cancel()
        stream = nil
        hud.setPaused(true, message: message, allowResume: allowResume)
    }

    private func scrollAction(_ action: CaptureAction, hud: CaptureScrollHUD, screen: NSScreen) {
        guard let stitch, let region = scrollRegion, hasFrame, !hud.isHidden else { return }
        if action == .undo && !hud.canUndo { return }
        switch action {
        case .pause: pause(hud, message: "已暂停，回到上次位置再继续")
        case .resume: startStream(hud)
        case .undo, .finish:
            pause(hud, message: "处理中…", allowResume: false)
            hud.isHidden = true
            panel?.ignoresMouseEvents = true
            operation = Task {
                do {
                    if action == .undo {
                        let update = try await stitch.undo()
                        try Task.checkCancellation()
                        hud.update(update, width: Int(region.pixels.width))
                        hud.setPaused(true, message: "已撤回，请向上回滚后继续")
                        hud.isHidden = false
                        panel?.ignoresMouseEvents = false
                        panel?.makeKey()
                    } else {
                        let image = try await stitch.result()
                        try Task.checkCancellation()
                        preview(image, on: screen, source: region.screenRect(on: screen))
                    }
                } catch {
                    if !Task.isCancelled { fail(error) }
                }
            }
        default: break
        }
    }

    private func savePicker() -> NSSavePanel {
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.png]
        picker.canCreateDirectories = true
        picker.nameFieldStringValue = "截图-\(Int(Date().timeIntervalSince1970)).png"
        return picker
    }

    private func savePin(_ image: CGImage, in pin: NSPanel) {
        guard pin.attachedSheet == nil else { return }
        let picker = savePicker()
        activateForDialog()
        picker.beginSheetModal(for: pin) { response in
            guard response == .OK, let url = picker.url else { return }
            Task { @MainActor in
                do { try await Self.writePNG(image, to: url) }
                catch { NSAlert(error: error).runModal() }
            }
        }
    }

    private func save(_ image: CGImage) {
        let picker = savePicker()
        saving = true
        panel?.orderOut(nil)
        activateForDialog()
        picker.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let url = picker.url else {
                self.saving = false
                self.panel?.makeKeyAndOrderFront(nil)
                return
            }
            self.operation = Task {
                do {
                    try await Self.writePNG(image, to: url)
                    self.saving = false
                    self.end()
                } catch {
                    self.saving = false
                    self.notice("未能保存截图", detail: error.localizedDescription)
                }
            }
        }
    }

    nonisolated static func writePNG(_ image: CGImage, to url: URL) async throws {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureError.empty }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.empty }
        try data.write(to: url, options: .atomic)
    }

    private func copyFailed() {
        notice("未能复制图片", detail: "剪贴板可能暂时不可用，或图片过大。请重试或保存为 PNG。")
    }

    private func activateForDialog() {
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func notice(_ title: String, detail: String) {
        activateForDialog()
        panel?.orderOut(nil)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "知道了")
        alert.runModal()
        panel?.makeKeyAndOrderFront(nil)
    }

    private func fail(_ error: Error) {
        let nsError = error as NSError
        let denied = error as? CaptureError == .denied ||
            (nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.Code.userDeclined.rawValue)
        end()
        if denied {
            activateForDialog()
            let alert = NSAlert()
            alert.messageText = "允许 note-todo 截图"
            alert.informativeText = ScreenCapturePermission.guidance(
                for: ProcessInfo.processInfo.operatingSystemVersion, app: Bundle.main.bundleURL)
            alert.addButton(withTitle: "打开系统设置")
            alert.addButton(withTitle: "在访达中显示应用")
            alert.addButton(withTitle: "取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                // A grant may have arrived while the help dialog was visible.
                if error as? CaptureError == .denied && ScreenCapturePermission.shared.requestIfNeeded() {
                    start(mode)
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            case .alertSecondButtonReturn:
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            default: break
            }
        } else {
            notice("截图失败", detail: error.localizedDescription)
        }
    }
}
