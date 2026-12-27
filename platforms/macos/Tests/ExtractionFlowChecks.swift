import AppKit
import Carbon

@main
struct ExtractionFlowChecks {
    @MainActor static func children(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { children($0) }
    }

    @MainActor static func shortcuts() {
        let domain = "note-todo.tests.shortcuts." + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: prefs)
        let shot = ClipboardHotKey.capture, text = ClipboardHotKey.text
        precondition(!settings[.area].enabled && !settings[.text].enabled)
        var first = CaptureCommand.area.preset
        first.modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        first.enabled = true
        first.keyCode = UInt32(kVK_F17)
        var second = first
        second.keyCode = UInt32(kVK_F18)
        second.modifiers = 0
        defer { text.stop(); shot.stop() }
        precondition(shot.apply(first) && text.apply(second))
        precondition(!text.apply(first) && text.activeShortcut == second)
        precondition(shot.activeShortcut == first)
        precondition(ClipboardHotKey.pauseForRecording())
        precondition(text.activeShortcut == nil && shot.activeShortcut == nil)
        ClipboardHotKey.resumeAfterRecording()
        precondition(shot.activeShortcut == first && text.activeShortcut == second)
        settings[.area] = first
        settings[.text] = second
        let reopened = AppSettings(defaults: UserDefaults(suiteName: domain)!)
        precondition(reopened[.area] == first && reopened[.text] == second)
        var hits: [String] = []
        shot.onActivate = { hits.append("area") }
        text.onActivate = { hits.append("text") }
        func fire(_ signature: OSType, id: UInt32) {
            var event: EventRef?
            var tag = EventHotKeyID(signature: signature, id: id)
            precondition(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                                    0, 0, &event) == noErr)
            defer { ReleaseEvent(event) }
            precondition(SetEventParameter(event, EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &tag) == noErr)
            _ = SendEventToEventTarget(event, GetApplicationEventTarget())
        }
        // Deliver local Carbon events only. No system keypress or external app.
        fire(0x43415054, id: 1)
        precondition(hits.isEmpty)
        fire(0x43415054, id: 2)
        fire(0x54455854, id: 3)
        precondition(hits == ["area", "text"])
        // Include every launcher and exercise registration without sending system input.
        precondition(CaptureCommand.allCases.count == 9)
        precondition(ClipboardHotKey.actions.count == 10)
        for (i, command) in CaptureCommand.allCases.enumerated() {
            let hotKey = command.hotkey
            precondition(!command.preset.enabled)
            if i < 2 { continue }
            var binding = first
            binding.keyCode = UInt32([kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F19][i - 2])
            precondition(hotKey.apply(binding))
            settings[command] = binding
            precondition(reopened[command] == binding)
            hotKey.onActivate = { hits.append(command.rawValue) }
            fire(0x53435430 + UInt32(i), id: 1)
            precondition(hits.last == command.rawValue)
        }
        precondition(ClipboardHotKey.pauseForRecording())
        precondition(ClipboardHotKey.actions.allSatisfy { $0.activeShortcut == nil })
        ClipboardHotKey.resumeAfterRecording()
        precondition(CaptureCommand.allCases.allSatisfy { $0.hotkey.activeShortcut == settings[$0] })
        let migrated = CaptureKeyMap(defaults: prefs, respecting: [CaptureKey.save.preset])
        precondition(!migrated[.save].enabled)
        let oldPreview = CaptureKey.pencil.preset
        prefs.set(try! JSONEncoder().encode(oldPreview), forKey: "capture.local.text")
        let upgraded = CaptureKeyMap(defaults: prefs)
        precondition(!upgraded[.pencil].enabled && upgraded.match(oldPreview, scope: .preview) == .text)
        prefs.removeObject(forKey: "capture.local.text")
        let keys = CaptureKeyMap(defaults: prefs)
        precondition(keys[.save].enabled)
        precondition(keys.save(first, for: .save) != nil)
        precondition(!shot.apply(CaptureKey.save.preset, checkCaptureKeys: true))
        precondition(shot.activeShortcut == first)
        for command in CaptureCommand.allCases { command.hotkey.stop() }
        // Plain keys can be shared across scopes, never between global actions.
        let bare = CaptureKey.pin.preset
        precondition(shot.apply(bare, checkCaptureKeys: true))
        precondition(!text.apply(bare, checkCaptureKeys: true))
        precondition(keys.save(bare, for: .pin) == nil)
        precondition(CaptureKeyMap(defaults: prefs, respecting: [bare])[.pin].enabled)
        shot.stop()
        for command in CaptureCommand.allCases {
            settings[command] = bare
            precondition(reopened[command] == bare)
            precondition(command.hotkey.apply(reopened[command], checkCaptureKeys: true))
            command.hotkey.stop()
        }
        print("PASS: single F18 dispatch, all 9 bare P bindings, reload and global conflict")
        for key in CaptureKey.allCases {
            precondition(keys.conflict(key.preset, replacing: key) == nil)
            var custom = first
            custom.keyCode = UInt32(kVK_ANSI_R)
            precondition(keys.save(custom, for: key) == nil)
            precondition(CaptureKeyMap(defaults: prefs)[key] == custom)
            precondition(keys.match(custom, scope: key.scope) == key)
            precondition(keys.match(key.preset, scope: key.scope) != key)
            custom.enabled = false
            precondition(keys.save(custom, for: key) == nil)
            custom.enabled = true
            precondition(keys.match(custom, scope: key.scope) == nil)
            precondition(keys.save(key.preset, for: key) == nil)
        }
        precondition(keys.save(CaptureKey.pin.preset, for: .save) != nil)
        precondition(keys[.save] == CaptureKey.save.preset)
        precondition(keys.match(CaptureKey.switchMode.preset, scope: .scrolling) == .pauseResume)
        precondition(keys.match(CaptureKey.confirmCopy.preset, scope: .scrolling) == .finish)
        print("PASS: 9 launchers, \(CaptureKey.allCases.count) contextual shortcuts, disable, restore, reload, and conflict protection")
        print("PASS: shortcuts default off, independent registration, conflict rollback and event dispatch")
    }

    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let previous = NSWorkspace.shared.frontmostApplication
        defer { previous?.activate(options: []) }
        shortcuts()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bitmap = CGContext(data: nil, width: 740, height: 144, bitsPerComponent: 8, bytesPerRow: 2960,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 740, height: 144))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        ("周五提交项目报告  Note 123" as NSString).draw(at: NSPoint(x: 24, y: 50),
            withAttributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let png = ScreenshotClipboard.write(bitmap.makeImage()!, to: board)!
        precondition(board.data(forType: .png) == png)
        precondition(ScreenshotClipboard.fitsHistory(bitmap.makeImage()!, png: png))
        precondition(!ScreenshotClipboard.fitsHistory(bitmap.makeImage()!, png: Data(count: 20 * 1024 * 1024 + 1)))
        do {
            let large = CGContext(data: nil, width: 4001, height: 4000, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            let image = large.makeImage()!
            let copy = ScreenshotClipboard.write(image, to: board)!
            precondition(!ScreenshotClipboard.fitsHistory(image, png: copy) && board.data(forType: .png) == copy)
            precondition(NSBitmapImageRep(data: copy)?.pixelsWide == image.width)
        }
        precondition(ScreenshotClipboard.write(bitmap.makeImage()!, to: board) == png)
        print("PASS: large screenshot copied at original size without recording in history")
        let count = board.changeCount
        let card = ClipboardCardView(frame: NSRect(x: 0, y: 0, width: 290, height: 80))
        var item = HistoryItem(id: "demo", content: png.base64EncodedString(), preview: "图片",
                               timestamp: Date(), isFavorite: false, kind: "image")
        card.configure(with: item)
        let button = children(card).compactMap { $0 as? NSButton }.first { $0.toolTip == "在本机提取图片文字" }!
        precondition(!button.isHidden)
        let controller = NotchContentViewController(initialNotes: [], storageInfo: ("测试", false))
        let panel = NotchPanel(contentController: controller)
        panel.show()
        defer { panel.orderOut(nil) }
        TextExtractionPanel.onDraft = { controller.insertRecognizedDraft($0) }
        TextExtractionPanel.onCopy = { ClipboardMonitor.write(content: $0, kind: "text", to: board) }
        button.performClick(nil)
        let result = app.windows.compactMap { $0 as? TextExtractionPanel }.first!
        for _ in 0..<1200 where result.isProcessing { try await Task.sleep(for: .milliseconds(100)) }
        print("Recognition", result.result)
        precondition(!result.isProcessing && result.result.contains("项目报告") && result.result.contains("123"))
        precondition(board.changeCount == count)
        let views = children(result.contentView!)
        precondition(views.compactMap { $0 as? NSTextView }.count == 1)
        precondition(!views.contains { $0 is NSSegmentedControl || $0 is CaptureText })
        if let directory = ProcessInfo.processInfo.environment["CAPTURE_QA"] {
            let view = result.contentView!
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            try image.representation(using: .png, properties: [:])!.write(
                to: URL(fileURLWithPath: directory).appendingPathComponent("ocr-preview.png"))
        }
        result.copyResult()
        precondition(board.string(forType: .string) == result.result)
        result.startNote()
        let notes = children(controller.view).compactMap { $0 as? NotesView }.first!
        precondition(notes.hasUnsavedEdits && notes.draftText == result.result)
        precondition(!controller.insertRecognizedDraft("禁止覆盖") && notes.draftText == result.result)
        let editor = notes.preferredInputResponder as! NSTextView
        let undo = editor.undoManager!
        editor.insertText("！", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        precondition(notes.draftText == result.result + "！" && undo.canUndo)
        undo.undo()
        precondition(notes.draftText == result.result && undo.canRedo)
        notes.cancelEditing()
        precondition(!undo.canUndo && !undo.canRedo)
        item.kind = "text"
        card.configure(with: item)
        precondition(button.isHidden)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        try png.write(to: file)
        let recognized = try await OfflineText.shared.extract(.file(file))
        precondition(recognized == result.result)
        print("PASS: screenshot PNG, image history OCR, editable result, private clipboard, file, draft protection")
    }
}
