import AppKit
import ClipboardNotesCore

@main
struct StartupChecks {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--seed" {
            let path = CommandLine.arguments[2] + "/Library/Application Support/ClipboardNotes/clipboard_notes.db"
            precondition(!FileManager.default.fileExists(atPath: path))
            let core = cbn_init(path)!
            defer { cbn_destroy(core) }
            for i in 0..<5 {
                let id = cbn_create_note(core, "启动测试 \(i)\n检查保存的便签")!
                cbn_free_string(id)
            }
            let body = String(repeating: "0123456789", count: 102)
            for i in 0..<1000 {
                precondition(cbn_add_clipboard_text(core, "\(i) \(body)", nil) == CbnSuccess)
            }
            return
        }
        // Fail before constructing AppDelegate/RustCore if Foundation isn't isolated.
        let testHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        precondition(support.path.hasPrefix(testHome + "/"), "Test must not open the user's database")
        let fixed = CommandLine.arguments.contains("fixed")
        let measureOCR = CommandLine.arguments.contains("--measure-ocr")
        let delay: TimeInterval = CommandLine.arguments.contains("--measure") ? 60 : 1
        UserDefaults.standard.setVolatileDomain([
            "panel.displayMode": fixed ? 1 : 0,
            "panel.topReveal": false,
            "features.clipboard.enabled": false,
            "SUEnableAutomaticChecks": false,
            "SUHasLaunchedBefore": true
        ], forName: UserDefaults.argumentDomain)

        let start = ProcessInfo.processInfo.systemUptime
        let observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main
        ) { _ in
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                var usage = rusage_info_v4()
                let result = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                        proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
                    }
                }
                precondition(result == 0)
                print("launch_ms=\(elapsed) delay_s=\(delay) footprint_bytes=\(usage.ri_phys_footprint)")
                if measureOCR {
                    Task { @MainActor in
                        await measureRecognition(long: fixed)
                        checkLaunch(fixed: fixed)
                    }
                } else {
                    checkLaunch(fixed: fixed)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + (measureOCR ? 240 : 15)) {
            fatalError("Application launch checks timed out")
        }
        withExtendedLifetime(observer) {
            ClipboardNotesApp.main()
        }
    }

    // Include actual AppDelegate callbacks, session visibility, floating OCR
    // panel and editor. Use synthetic text, never the screen or pasteboard.
    @MainActor
    private static func measureRecognition(long: Bool) async {
        let panel = NSApp.windows.compactMap { $0 as? NotchPanel }.first!
        let session = CaptureSession.shared
        let width = long ? 960 : 1280
        let rows = long ? 150 : 9
        let inline = CommandLine.arguments.contains("--inline-text")
        weak var lastCanvas: CaptureCanvas?
        func sample(_ label: String) {
            var usage = rusage_info_v4()
            withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    precondition(proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) == 0)
                }
            }
            print(label, String(format: "footprint %.1f MiB, peak %.1f MiB",
                Double(usage.ri_phys_footprint)/1048576, Double(usage.ri_lifetime_max_phys_footprint)/1048576))
        }
        func trial(_ n: Int) async {
            let frame = NSRect(x: 0, y: 0, width: width, height: rows * 80)
            let bitmap = CGContext(data: nil, width: width, height: rows * 80, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
            bitmap.fill(frame)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
            for index in 0..<rows {
                let label = String(format: "第 %03d 行  截图识别  Note %03d  周五提交项目报告", index+1, index+1)
                (label as NSString).draw(at: NSPoint(x: 24, y: rows * 80 - 56 - index * 80),
                    withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
            session.show(bitmap.makeImage()!)
            precondition(panel.isVisible == long && session.isActive)
            let viewer = NSApp.windows.compactMap { $0.contentView as? CaptureViewer }.first { $0.window?.isVisible == true }!
            let begin = ProcessInfo.processInfo.systemUptime
            if inline {
                lastCanvas = viewer.canvas
                let window = viewer.window as! CapturePanel
                window.handleKey?(.selectText)
                weak let layer = window.textSelection
                precondition(session.isActive && layer != nil)
                while layer?.isProcessing == true { try? await Task.sleep(for: .milliseconds(10)) }
                weak let page = layer?.page
                let output = page?.text()?.components(separatedBy: "\n") ?? []
                precondition(output.count == rows && output.allSatisfy { $0.contains("提交项目报告") })
                precondition(!NSApp.windows.contains { $0 is TextExtractionPanel && $0.isVisible })
                print("Inline", width, "x", rows * 80, "request", n, "seconds", ProcessInfo.processInfo.systemUptime - begin)
                sample("Selected")
                window.handleKey?(.close)
                precondition(window.isVisible && window.textSelection == nil && page == nil)
                window.handleKey?(.close)
                try? await Task.sleep(for: .milliseconds(100))
                precondition(!session.isActive && layer == nil && panel.isVisible == long)
                return
            }
            (viewer.window as! CapturePanel).handleKey?(.text)
            precondition(panel.isVisible == long && !session.isActive)
            let result = NSApp.windows.compactMap { $0 as? TextExtractionPanel }.first { $0.isVisible }!
            while result.isProcessing { try? await Task.sleep(for: .milliseconds(10)) }
            let elapsed = ProcessInfo.processInfo.systemUptime - begin
            let output = result.result.components(separatedBy: "\n")
            precondition(output.count == rows && output.allSatisfy { $0.contains("提交项目报告") })
            print("Image", width, "x", rows * 80, "request", n, "seconds", elapsed)
            sample("Result")
            result.close()
        }
        sample("Before")
        for n in 1...(inline ? (long ? 3 : 6) : (long ? 1 : 4)) {
            await trial(n)
            try? await Task.sleep(for: .milliseconds(100))
            if inline {
                precondition(lastCanvas == nil, "Closed screenshot retained its canvas")
                sample("Released")
            }
        }
        try? await Task.sleep(for: .seconds(60))
        sample("Closed 60s")
    }

    @MainActor
    private static func checkLaunch(fixed: Bool) {
        let app = NSApplication.shared
        precondition(app.activationPolicy() == .accessory)
        let panels = app.windows.compactMap { $0 as? NotchPanel }
        precondition(panels.count == 1, "Launch must create exactly one main panel")
        let panel = panels[0]
        precondition(panel.isVisible == fixed, "Launch must respect the saved display mode")
        assertOnlyMainPanelVisible(panel)
        precondition(ClipboardMonitor.shared == nil && !app.windows.contains { $0 is ClipboardQuickPanel })
        precondition((panel.contentController != nil) == fixed)
        let initialViews = descendants(panel.contentView!)
        precondition(!initialViews.contains { $0 is SettingsView || $0 is ClipboardView })
        precondition(initialViews.filter { $0 is NoteCardView }.count == (fixed ? 5 : 0))
        // Exercise the delegate's actual capture lifecycle without reading the desktop.
        let sample = CGContext(data: nil, width: 160, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let session = CaptureSession.shared
        session.show(sample.makeImage()!)
        precondition(panel.isVisible == fixed && session.isActive, "Capture changed main panel visibility")
        let preview = app.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }!
        preview.handleKey?(.close)
        precondition(panel.isVisible == fixed && !session.isActive)
        assertOnlyMainPanelVisible(panel)
        // Cmd+, must use the real settings page in the existing panel.
        guard let menu = app.mainMenu else { fatalError("Missing application menu") }
        perform(menu, key: key(",", code: 43, window: panel))
        let settings = descendants(panel.contentView!).compactMap { $0 as? SettingsView }
        precondition(settings.count == 1 && !settings[0].isHiddenOrHasHiddenAncestor,
                     "Settings must open inside the main panel")
        precondition(settings[0].window === panel)
        let source = CommandLine.arguments.contains("source")
        let tabs = descendants(settings[0]).compactMap { $0 as? NSSegmentedControl }
            .first { $0.label(forSegment: 0) == "面板" }!
        tabs.selectedSegment = 2
        tabs.sendAction(tabs.action, to: tabs.target)
        let controls = descendants(settings[0])
        let hasUpdateButton = controls.compactMap { $0 as? NSButton }.contains { $0.title == "检查更新…" }
        precondition(AppUpdater.shared.isAvailable == !source && hasUpdateButton == !source)
        if source {
            precondition(!AppUpdater.shared.automaticallyChecks)
            precondition(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue.contains("test123+") })
            checkSourceAnnotation()
        }
        assertOnlyMainPanelVisible(panel)
        guard let delegate = app.delegate as? AppDelegate else { fatalError("Missing retained app delegate") }
        for visible in [false, true] {
            if !visible { panel.orderOut(nil) }
            let useDefaultReopen = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: visible)
            precondition(!useDefaultReopen, "Handled reopen must suppress automatic window creation")
            precondition(panel.isVisible)
            precondition(settings[0].window === panel && !settings[0].isHiddenOrHasHiddenAncestor)
            assertOnlyMainPanelVisible(panel)
        }
        let controller = panel.contentController!
        precondition(descendants(controller.view).filter { $0 is NoteCardView }.count == 5)
        // Exercise the actual Rust visitor without enabling the system clipboard monitor.
        var options = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        options["features.clipboard.enabled"] = true
        UserDefaults.standard.setVolatileDomain(options, forName: UserDefaults.argumentDomain)
        controller.refreshFeatureAvailability()
        controller.reloadClipboardHistory()
        precondition(!descendants(controller.view).contains { $0 is ClipboardView })
        controller.openClipboard()
        let history = descendants(controller.view).compactMap { $0 as? ClipboardView }.first!
        precondition(history.count == 1000)
        panel.orderOut(nil)
        let core = RustCore.shared
        let text = "重新唤起 📝\n完整正文"
        precondition(core.addClipboardText(text, sourceApp: nil))
        controller.reloadClipboardHistory()
        precondition(history.count == 1000, "Captures must not reload a hidden window")
        panel.show()
        precondition(history.count == 1001)
        let row = core.searchHistory(query: "重新唤起", limit: 1, scope: .recent)!.first!
        precondition(row.content == text && core.setHistoryFavorite(id: row.id, favorite: true))
        precondition(core.searchHistory(query: "重新唤起", limit: 1, scope: .unstarred)?.isEmpty == true)
        precondition(core.searchHistory(query: "", limit: 1, scope: .favorites)?.first?.content == text)
        precondition(core.searchHistory(query: "重新唤起", limit: 1, scope: .recent)?.first?.isFavorite == true)
        controller.openSettings()
        precondition(core.trimHistory(to: 50))
        controller.reloadClipboardHistory()
        precondition(history.count == 1001)
        controller.openClipboard()
        precondition(history.count == 50)
        precondition(ClipboardMonitor.shared == nil)
        print("Startup checks passed (\(CommandLine.arguments[1])): launch, reopen, in-panel settings")
        let result = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!)
            .appendingPathComponent("passed")
        try! Data("passed\n".utf8).write(to: result)
        app.terminate(nil)
    }

    // Source installs should support annotation even before screen access is granted.
    @MainActor
    private static func checkSourceAnnotation() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("本机贴图标注测试", forType: .string)
        let session = CaptureSession { _ in fatalError("Unexpected screen capture") }
        session.pinClipboard(board)
        let pin = NSApp.windows.compactMap { $0.contentView as? CapturePin }.first { $0.window?.isVisible == true }!
        let menu = pin.actionsMenu()
        let index = menu.indexOfItem(withTitle: CaptureAction.annotate.tip)
        precondition(index >= 0)
        menu.performActionForItem(at: index)
        let editor = NSApp.windows.compactMap { $0.contentView as? CaptureViewer }.first { $0.window?.isVisible == true }!
        precondition(editor.canvas.tool != nil)
        (editor.window as? CapturePanel)?.handleKey?(.mosaic)
        precondition(editor.canvas.tool == .mosaic)
        (editor.window as? CapturePanel)?.handleKey?(.apply)
        precondition(pin.window?.isVisible == true && !session.isActive)
        (pin.window as? CapturePanel)?.handleKey?(.close)
        print("Source build: updates disabled, clipboard annotation and apply passed")
    }

    @MainActor
    private static func perform(_ menu: NSMenu, key: NSEvent) {
        precondition(menu.performKeyEquivalent(with: key))
        // NSMenu can defer action dispatch until after its highlight animation.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
    }

    @MainActor
    private static func key(_ character: String, code: UInt16, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character.lowercased(), isARepeat: false, keyCode: code)!
    }

    @MainActor
    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    @MainActor
    private static func assertOnlyMainPanelVisible(_ panel: NotchPanel) {
        let unexpected = NSApp.windows.filter {
            $0.isVisible && $0 !== panel && ($0.canBecomeKey || $0.canBecomeMain)
        }
        precondition(unexpected.isEmpty, "Unexpected launch windows: \(unexpected.map { "\(type(of: $0)): \($0.title)" })")
    }
}
