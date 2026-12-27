import AppKit
import ImageIO
@preconcurrency import ScreenCaptureKit

private struct Failure: Error { let reason: String }

@main @MainActor
struct CaptureUIChecks {
    static func main() {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        if CommandLine.arguments.contains("--fixture") {
            CaptureFixture().run()
            return
        }
        alarm(70)
        Task {
            do {
                let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
                let stub = CaptureStub(screen: screen)
                if CommandLine.arguments.contains("--measure") {
                    try await measure(stub, screen: screen, live: CommandLine.arguments.contains("--live"))
                    exit(0)
                }
                try await permissions(screen)
                try await synthetic(stub)
                try await annotations(stub)
                try clipboardPins(stub)
                if CommandLine.arguments.contains("--live") {
                    try require(CGPreflightScreenCaptureAccess(), "No existing capture permission, skipping real capture")
                    try await real(stub, screen)
                }
                print("Capture UI checks passed")
                exit(0)
            } catch {
                let reason = (error as? Failure)?.reason ?? "capture API failed (\((error as NSError).code))"
                FileHandle.standardError.write(Data("FAIL: \(reason)\n".utf8))
                exit(1)
            }
        }
        NSApp.run()
    }

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw Failure(reason: message) }
    }

    static func permissions(_ screen: NSScreen) async throws {
        var allowed = false, requests = 0
        let permission = ScreenCapturePermission(preflight: { allowed }, request: {
            requests += 1
            return false
        })
        let source = CaptureScreenSource(screen: screen, permission: permission)
        for _ in 0..<2 {
            do {
                _ = try await source.desktop()
                throw Failure(reason: "captured without permission")
            } catch CaptureError.denied {}
        }
        try require(!permission.granted && requests == 0, "preflight triggered a permission request")
        try require(!permission.requestIfNeeded() && !permission.requestIfNeeded() && requests == 1,
                    "repeated system prompts after denial")
        allowed = true
        try require(permission.granted && permission.requestIfNeeded() && requests == 1, "missed external grant")
        allowed = false
        try require(!permission.granted, "stale grant after revocation")
        let first = ScreenCapturePermission(preflight: { false }, request: { true })
        try require(first.requestIfNeeded(), "initial grant ignored")
        for (major, title) in [(13, "屏幕录制"), (14, "屏幕与系统音频录制"), (27, "录屏与系统录音")] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: 0, patchVersion: 0)
            let app = URL(fileURLWithPath: "/Applications/note-todo.app")
            let text = ScreenCapturePermission.guidance(for: os, app: app)
            try require(text.contains(title) && text.contains(app.path), "wrong capture permission guidance")
        }
        print("PASS capture preflight, explicit request, denial, grant, revocation and app path")
    }

    static func wait(_ message: String, until done: () -> Bool) async throws {
        for _ in 0..<160 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Failure(reason: message)
    }

    static func view<T: NSView>(_ type: T.Type) -> T? {
        NSApp.windows.compactMap { $0.isVisible ? $0.contentView as? T : nil }.first
    }

    static func find<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { find(type, in: $0) }
    }

    static func button(_ command: CaptureAction, _ view: NSView) -> CaptureButton? {
        find(CaptureButton.self, in: view).first { $0.command == command && !$0.isHiddenOrHasHiddenAncestor }
    }

    static func press(_ command: CaptureAction, _ view: NSView) throws {
        if let pin = view as? CapturePin {
            let menu = pin.actionsMenu()
            guard let index = menu.items.firstIndex(where: { ($0.representedObject as? String) == command.rawValue }) else {
                throw Failure(reason: "pin menu missing command")
            }
            menu.performActionForItem(at: index)
            return
        }
        guard let button = button(command, view), button.isEnabled else {
            throw Failure(reason: "Missing or disabled \(command.rawValue)")
        }
        button.performClick(nil)
    }

    static func select(_ rect: CGRect, in overlay: CaptureOverlay) {
        func event(_ kind: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: overlay.window!.windowNumber, context: nil,
                               eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        let end = CGPoint(x: rect.maxX, y: rect.maxY)
        overlay.mouseDown(with: event(.leftMouseDown, rect.origin))
        if !rect.isEmpty { overlay.mouseDragged(with: event(.leftMouseDragged, end)) }
        overlay.mouseUp(with: event(.leftMouseUp, end))
    }

    static func pixels(_ image: CGImage) -> Data {
        var bytes = Data(count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    // Only called with a generated agenda. Never render a captured window or desktop.
    static func renderSynthetic(_ view: NSView, rect: CGRect, name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["CAPTURE_SYNTHETIC_OUTPUT"] else { return }
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure(reason: "render") }
        view.cacheDisplay(in: rect, to: rep)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
        try rep.representation(using: .png, properties: [:])!.write(to: url, options: .withoutOverwriting)
    }

    static func synthetic(_ stub: CaptureStub) async throws {
        let session = CaptureSession { _ in stub }
        var states = [Bool]()
        var copy: CGImage?, text: CGImage?
        session.onActivity = { states.append($0) }
        session.onCopy = { copy = $0; return true }
        session.onText = { text = $0 }
        session.start(.area)
        session.start(.screen)
        try await wait("area not shown") { view(CaptureOverlay.self) != nil }
        let area = view(CaptureOverlay.self)!
        let rect = CaptureStub.card
        area.appearance = NSAppearance(named: .darkAqua)
        select(rect, in: area)
        let actions = find(CaptureButton.self, in: area).filter { !$0.isHiddenOrHasHiddenAncestor }
        try require(actions.filter(\.primary).map(\.command) == [.copy], "ambiguous capture primary action")
        try require(actions.allSatisfy { $0.superview!.bounds.contains($0.frame) && $0.frame.height >= 30 },
                    "capture action clipped or too small")
        let scale = CGFloat(stub.image.width) / area.bounds.width
        try require(area.region?.sourceRect == CGRect(x: rect.minX, y: area.bounds.height - rect.maxY, width: rect.width, height: rect.height),
                    "wrong top-left origin")
        let sample = CGRect(x: 0, y: 95, width: 680, height: 380)
        try renderSynthetic(area, rect: sample, name: "area")
        let originalWindow = area.window
        var copiedText = ""
        session.onCopyText = { copiedText = $0; return true }
        try press(.selectText, area)
        weak let layer = find(CaptureText.self, in: area).first
        try require(layer != nil && area.selectingText && area.window === originalWindow && text == nil, "OCR left selection")
        for _ in 0..<900 where layer?.isProcessing == true { try await Task.sleep(for: .milliseconds(50)) }
        weak let page = layer?.page
        let failure = find(NSTextField.self, in: area).compactMap(\.toolTip).joined(separator: ", ")
        try require(page != nil && copiedText.isEmpty, "inline OCR (busy \(layer?.isProcessing == true)): " + failure)
        func gesture(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            let point = layer!.convert(CGPoint(x: x, y: 40), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: area.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        layer!.mouseDown(with: gesture(.leftMouseDown, x: 97))
        layer!.mouseDragged(with: gesture(.leftMouseDragged, x: 76))
        layer!.mouseUp(with: gesture(.leftMouseUp, x: 76))
        try require(page?.hasSelection == true && area.selection == rect, "selection moved while picking text")
        try renderSynthetic(area, rect: sample, name: "inline-text")
        let commandC = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: area.window!.windowNumber, context: nil,
            characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        try require(area.window!.performKeyEquivalent(with: commandC), "inline copy shortcut")
        try require(copiedText == "周会" && copy == nil && session.isActive, "expected just 周会, got " + copiedText)
        layer!.selectAll(nil)
        try press(.copy, area)
        try require(copiedText.contains("项目周会") && copiedText.contains("交付时间"), "inline select all")
        try press(.selectText, area)
        try require(!area.selectingText && area.selection == rect, "selection did not restore")
        try await wait("text data retained after return") { page == nil }
        try await wait("text layer retained after return") { layer == nil }
        for _ in 0..<10 {
            try press(.selectText, area)
            weak let cancelled = find(CaptureText.self, in: area).first
            (area.window as! CapturePanel).handleKey?(.close)
            try require(!area.selectingText && area.window === originalWindow, "wrong window after cancel")
            try await wait("cancel retained OCR") { cancelled == nil }
        }
        print("PASS inline selection, reverse drag, Command-C, select all, restored selection, release and repeated cancellation")
        try press(.copy, area)
        try require(states == [true, false] && !session.isActive && copy?.width == Int(rect.width * scale), "area or reentry")
        session.start(.text)
        try await wait("direct text") { view(CaptureOverlay.self) != nil }
        select(rect, in: view(CaptureOverlay.self)!)
        try require(!session.isActive && text?.height == Int(rect.height * scale), "direct text handoff")
        let small = text!
        try require(small.bytesPerRow < small.width * 4 + 256, "crop retained desktop stride")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        try await CaptureSession.writePNG(small, to: file)
        let saved = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try require(saved?.width == small.width && saved?.height == small.height, "PNG encoding")
        session.start(.screen)
        try await wait("screen missing") { view(CaptureOverlay.self) != nil }
        let full = view(CaptureOverlay.self)!
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                   timestamp: 0, windowNumber: full.window!.windowNumber, context: nil,
                                   characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        try require(full.window!.performKeyEquivalent(with: key), "command-c")
        try require(copy === stub.image, "full screen altered")
        session.show(small)
        let preview = view(CaptureViewer.self)!
        try renderSynthetic(preview, rect: preview.bounds, name: "preview")
        try press(.selectText, preview)
        try await wait("no preview text") { preview.textSelection?.page != nil }
        let viewport = preview.window as! CapturePanel
        viewport.handleKey?(.zoomIn)
        try require(preview.textSelection?.frame == preview.canvas.bounds, "zoom broke image coordinates")
        viewport.handleKey?(.fit)
        viewport.handleKey?(.close)
        try require(viewport.isVisible && viewport.textSelection == nil, "back did not restore preview")
        try press(.pin, preview)
        try require(!session.isActive && states == [true, false, true, false, true, false, true, false], "pin activity")
        let pin = view(CapturePin.self)!
        try renderSynthetic(pin, rect: pin.bounds, name: "pin")
        let before = pin.window!.frame
        try require(before.size == rect.size && pin.subviews.isEmpty && !pin.window!.hasShadow &&
                    pin.window!.alphaValue == 1, "pin border, shadow, opacity or dimensions")
        let menu = pin.actionsMenu()
        try require(!pin.borderless && menu.item(withTitle: "无边框")?.state == .off, "missing visible default border")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "无边框"))
        try require(pin.borderless && pin.actionsMenu().item(withTitle: "无边框")?.state == .on &&
                    pin.toolTip == nil && pin.window?.frame == before, "border toggle moved or decorated pin")
        try renderSynthetic(pin, rect: pin.bounds, name: "borderless")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "无边框"))
        try require(!pin.borderless && pin.toolTip != nil && pin.window?.frame == before, "failed to restore border")
        let opacity = menu.items.compactMap(\.submenu).first!
        opacity.performActionForItem(at: opacity.indexOfItem(withTag: 50))
        try require(pin.window!.alphaValue == 0.5, "opacity menu")
        pin.adjustOpacity(-50)
        try require(abs(pin.window!.alphaValue - 0.1) < 0.001, "invisible pin")
        pin.adjustOpacity(60)
        try press(.zoomIn, pin)
        try require(pin.window!.frame.height > before.height, "pin did not zoom")
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "原始大小"))
        try require(pin.window!.frame.size == before.size, "reset to native size")
        pin.window!.setFrameOrigin(CGPoint(x: before.minX + 5, y: before.minY))
        try require(pin.window!.frame.minX == before.minX + 5, "pin did not move")
        copy = nil
        text = nil
        try press(.copy, pin)
        try press(.text, pin)
        try require(copy === small && text === small && pin.window!.isVisible, "pin changed original")
        session.start(.window)
        try await wait("window selection missing") { view(CaptureOverlay.self) != nil }
        view(CaptureOverlay.self)!.window!.cancelOperation(nil)
        try require(pin.window?.isVisible == true && !session.isActive, "pin lifetime")
        try press(.close, pin)
        try require(view(CapturePin.self) == nil && states.count == 10, "close")
        print("PASS area, full screen, direct OCR handoff, PNG, pin movement/zoom/copy/OCR, cancel and activity")

        session.start(.pin)
        try await wait("direct pin selection") { view(CaptureOverlay.self) != nil }
        select(rect, in: view(CaptureOverlay.self)!)
        let direct = view(CapturePin.self)!
        try require(!session.isActive, "direct pin did not return control")
        let window = direct.window!
        let sourceRect = rect.offsetBy(dx: window.screen!.frame.minX, dy: window.screen!.frame.minY)
        try require(window.frame == sourceRect && !window.hasShadow && direct.bounds.size == sourceRect.size,
                    "direct pin not at original coordinates")
        try require(window.alphaValue == 1 && !direct.borderless, "appearance leaked from another pin")
        func keypress(_ key: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: key)!)
        }
        let map = CaptureKeyMap.shared
        let original = map[.text]
        defer { _ = map.save(original, for: .text) }
        let custom = ClipboardShortcut(enabled: true, keyCode: 15, modifiers: 0) // R
        text = nil
        try require(map.save(custom, for: .text) == nil, "bind R")
        try require(direct.actionsMenu().items.contains { ($0.representedObject as? String) == CaptureAction.text.rawValue && $0.title.contains(custom.displayName) }, "pin shortcut hint is stale")
        keypress(17) // T
        keypress(15, .shift)
        try require(text == nil, "old binding or wrong modifiers still fired")
        keypress(15)
        try require(text === direct.image, "R should invoke text on the existing pin")
        text = nil
        try require(CapturePanel.routeSingleKey(custom) && text === direct.image,
                    "Carbon single-key event did not reach the focused pin")
        var disabled = custom
        disabled.enabled = false
        try require(map.save(disabled, for: .text) == nil, "disable R")
        text = nil
        keypress(15)
        try require(!CapturePanel.routeSingleKey(custom) && text == nil, "disabled key still fired")
        keypress(53)
        try require(!window.isVisible, "Esc should close the pin")
        print("PASS direct pin, dynamic shortcut hint, exact modifiers, replacement and disable")

        for edge in [CGRect(x: 0, y: 0, width: 11, height: 13),
                     CGRect(x: 120.5, y: 247.5, width: 21.5, height: 20.5)] {
            session.start(.area)
            try await wait("edge pin selector") { view(CaptureOverlay.self) != nil }
            let box = view(CaptureOverlay.self)!
            select(edge, in: box)
            let expected = box.region!.screenRect(on: box.window!.screen!)
            try press(.pin, box)
            let result = view(CapturePin.self)!
            let host = result.window!.frame
            let actual = result.imageRect.offsetBy(dx: host.minX, dy: host.minY)
            try require(actual == expected, "edge pin frame \(actual) expected \(expected)")
            try press(.close, result)
        }
        print("PASS edge, tiny and odd-pixel pins, switchable border, no shadow, per-pin opacity and original size")
        stub.scrollingPage = small
        defer { stub.scrollingPage = nil; stub.fixedSidebar = false }
        for sidebar in [false, true] {
            stub.fixedSidebar = sidebar
            let expected = sidebar ? try CaptureStub.withSidebar(small) : small
            copy = nil
            session.start(.scroll)
            try await wait("scroll selection missing") { view(CaptureOverlay.self) != nil }
            let selector = view(CaptureOverlay.self)!
            select(CGRect(x: rect.minX, y: rect.minY + 52, width: rect.width, height: rect.height - 52), in: selector)
            let hud = view(CaptureScrollHUD.self)!
            try await wait("text card scroll failed to align") { hud.canUndo }
            let guide = view(CaptureGuide.self)!
            try require(stub.scrollControls == [CGWindowID(guide.window!.windowNumber),
                                                CGWindowID(hud.window!.windowNumber)],
                        "scroll exclusion must use this session's guide and HUD")
            if !sidebar { try renderSynthetic(hud, rect: hud.bounds, name: "scroll") }
            try press(.finish, hud)
            try await wait("scroll result missing") { view(CaptureViewer.self) != nil }
            try press(.copy, view(CaptureViewer.self)!)
            try require(copy?.width == small.width && copy?.height == small.height &&
                        copy.map { pixels($0) == pixels(expected) } == true, "stitched text card differs, sidebar=\(sidebar)")
        }
        print("PASS generated Chinese text page, scroll controls, lossless join with and without a fixed menu")
    }

    static func clipboardPins(_ stub: CaptureStub) throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = CaptureSession { _ in fatalError("Clipboard pin attempted screen capture") }
        board.setString("测试文字\n第二行", forType: .string)
        let revision = board.changeCount
        session.pinClipboard(board)
        guard let card = view(CapturePin.self) else { throw Failure(reason: "no clipboard text pin") }
        try require(!session.isActive && card.image.width > 32 && card.image.height > 32 && board.changeCount == revision,
                    "empty card or clipboard modified")
        try press(.close, card)
        board.clearContents()
        board.setString(String(repeating: "a", count: 4097), forType: .string)
        try require(CapturePin.clipboardImage(board, ratio: 1) == nil, "oversize text accepted")
        let sample = stub.image.cropping(to: CGRect(x: 10, y: 20, width: 128, height: 80))!
        board.clearContents()
        board.setData(NSBitmapImageRep(cgImage: sample).representation(using: .png, properties: [:])!, forType: .png)
        board.setString("fallback", forType: .string)
        session.pinClipboard(board)
        guard let pin = view(CapturePin.self) else { throw Failure(reason: "no clipboard image pin") }
        try require(pin.image.width == sample.width && pin.image.height == sample.height, "text displaced image")
        try press(.close, pin)
        print("PASS explicit private clipboard text and image pins, no screen capture or clipboard writes")
    }

    static func annotations(_ stub: CaptureStub) async throws {
        let session = CaptureSession { _ in stub }
        var copy: CGImage?
        session.onCopy = { copy = $0; return true }
        session.start(.area)
        try await wait("annotation source") { view(CaptureOverlay.self) != nil }
        let area = view(CaptureOverlay.self)!
        select(CaptureStub.card, in: area)
        let expected = area.region!.screenRect(on: area.window!.screen!)
        try press(.annotate, area)
        let viewer = view(CaptureViewer.self)!
        let canvas = viewer.canvas
        let original = viewer.image
        func pictureFrame(_ v: CaptureViewer) -> CGRect {
            v.window!.convertToScreen(v.canvas.convert(v.canvas.bounds, to: nil))
        }
        try require(pictureFrame(viewer) == expected && viewer.window?.hasShadow == false,
                    "editing moved selection or added a preview background")
        for button in find(CaptureButton.self, in: viewer) {
            try require(button.superview!.bounds.contains(button.frame), "tool outside toolbar")
        }
        func draw(_ viewer: CaptureViewer, _ from: CGPoint, _ to: CGPoint? = nil) {
            let canvas = viewer.canvas
            func mouse(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
                let point = CGPoint(x: canvas.bounds.width * p.x / 420, y: canvas.bounds.height * p.y / 212)
                return NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: canvas.window!.windowNumber, context: nil,
                    eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            let window = canvas.window!
            window.sendEvent(mouse(.leftMouseDown, from))
            if let to { window.sendEvent(mouse(.leftMouseDragged, to)) }
            window.sendEvent(mouse(.leftMouseUp, to ?? from))
        }
        try require(canvas.tool == .write && button(.undo, viewer)?.isEnabled == false, "initial tools")
        draw(viewer, CGPoint(x: 123, y: 28))
        guard let field = find(NSTextField.self, in: viewer).first(where: { $0.isEditable }),
              let editor = field.currentEditor() as? NSTextView else { throw Failure(reason: "text focus") }
        editor.insertText("时间待确认", replacementRange: NSRange(location: NSNotFound, length: 0))
        try require(canvas.typing && ClipboardHotKey.actions.allSatisfy(\.isRecording), "hotkeys not paused")
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try require(!canvas.typing && canvas.canUndo && !ClipboardHotKey.actions.contains(where: \.isRecording),
                    "text was lost or global keys were not restored")
        let textOnly = pixels(canvas.output()!)
        draw(viewer, CGPoint(x: 40, y: 110))
        let panel = viewer.window!
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
            panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        key(35, "p")
        key(17, "t")
        try require(canvas.typing && session.isActive && panel.isVisible, "shortcut interrupted annotation text")
        key(53, "\u{1b}")
        try require(!canvas.typing && session.isActive && pixels(canvas.output()!) == textOnly, "Esc did not discard input")
        try require(textOnly != pixels(original), "text not exported")
        try press(.arrow, viewer)
        draw(viewer, CGPoint(x: 222, y: 42), CGPoint(x: 246, y: 42))
        let withArrow = pixels(canvas.output()!)
        try require(textOnly != withArrow, "arrow missing")
        key(6, "z", .command)
        try require(pixels(canvas.output()!) == textOnly, "undo changed other marks")
        key(6, "z", [.command, .shift])
        try require(pixels(canvas.output()!) == withArrow && !canvas.canRedo, "redo lost arrow")
        try press(.undo, viewer)
        for (code, label, tool) in [(11, "b", CaptureAction.pencil), (4, "h", .marker), (46, "m", .mosaic)] {
            key(UInt16(code), label)
            try require(canvas.tool == tool, "drawing shortcut")
            draw(viewer, CGPoint(x: 14, y: 26), CGPoint(x: 160, y: 55))
            let result = pixels(canvas.output()!)
            try require(result != textOnly && !canvas.canRedo, "missing stroke or stale redo")
            try press(.undo, viewer)
            try press(.redo, viewer)
            try require(pixels(canvas.output()!) == result, "redo changed stroke")
            try press(.undo, viewer)
        }
        try press(.line, viewer)
        draw(viewer, CGPoint(x: 100, y: 118), CGPoint(x: 160, y: 118))
        let line = pixels(canvas.output()!)
        try require(line != textOnly, "horizontal line missing")
        try press(.eraser, viewer)
        draw(viewer, CGPoint(x: 125, y: 106), CGPoint(x: 125, y: 129))
        try require(pixels(canvas.output()!) != line, "eraser missed line")
        try press(.undo, viewer)
        try press(.undo, viewer)
        try press(.arrow, viewer)
        draw(viewer, CGPoint(x: 222, y: 42), CGPoint(x: 246, y: 42))
        try press(.rectangle, viewer)
        draw(viewer, CGPoint(x: 394, y: 57), CGPoint(x: 250, y: 28))
        try press(.ellipse, viewer)
        draw(viewer, CGPoint(x: 17, y: 74), CGPoint(x: 61, y: 107))
        try press(.cross, viewer)
        let noCross = pixels(canvas.output()!)
        draw(viewer, CGPoint(x: 337, y: 90))
        try require(pixels(canvas.output()!) != noCross, "cross stamp not drawn")
        try press(.undo, viewer)
        try press(.tick, viewer)
        let red = canvas.ink
        canvas.ink = NSColor(srgbRed: 0, green: 0.54, blue: 0.32, alpha: 1)
        draw(viewer, CGPoint(x: 337, y: 90))
        try require(pixels(canvas.output()!) != noCross, "check mark not drawn")
        canvas.ink = red
        try press(.number, viewer)
        draw(viewer, CGPoint(x: 337, y: 128))
        draw(viewer, CGPoint(x: 337, y: 169))
        try renderSynthetic(viewer, rect: viewer.bounds, name: "annotations")
        let bothNumbers = pixels(canvas.output()!)
        try press(.undo, viewer)
        try require(pixels(canvas.output()!) != bothNumbers, "number not drawn")
        draw(viewer, CGPoint(x: 337, y: 169))
        try require(pixels(canvas.output()!) == bothNumbers, "undo skipped a number")
        let output = canvas.output()!
        try require(output.width == original.width && output.height == original.height, "resampled output")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: file) }
        try await CaptureSession.writePNG(output, to: file)
        let decoded = CGImageSourceCreateWithURL(file as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        try require(decoded.map { pixels($0) == bothNumbers } == true, "saved PNG lost marks")
        viewer.zoom(1.5)
        try press(.annotate, viewer)
        try require(canvas.tool == nil && pixels(canvas.output()!) == pixels(output), "zoom or hide moved marks")
        try press(.pin, viewer)
        let pin = view(CapturePin.self)!
        try require(pin.window?.frame == expected && pixels(pin.image) == pixels(output), "annotated pin origin or pixels")
        let menu = pin.actionsMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "无边框"))
        pin.adjustOpacity(65)
        pin.toggleThumbnail()
        try require(pin.expandedScale != nil && pin.window!.frame.width < expected.width, "thumbnail")
        pin.toggleThumbnail()
        try require(pin.expandedScale == nil && pin.window?.frame.size == expected.size, "restore thumbnail")
        pin.window?.setFrameOrigin(expected.origin)
        func space(_ window: NSWindow) {
            window.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: " ",
                charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
        }
        space(pin.window!)
        let edit = view(CaptureViewer.self)!
        try require(pictureFrame(edit) == expected && edit.canvas.canUndo, "editor lost origin or previous marks")
        try press(.undo, edit)
        try require(pixels(edit.canvas.output()!) != bothNumbers, "cannot undo before last apply")
        try press(.redo, edit)
        try require(pixels(edit.canvas.output()!) == bothNumbers, "cannot redo before last apply")
        try press(.number, edit)
        draw(edit, CGPoint(x: 390, y: 90))
        let visible = find(CaptureButton.self, in: edit).filter { !$0.isHiddenOrHasHiddenAncestor }
        try require(visible.filter(\.primary).map(\.command) == [.apply] && button(.number, edit)?.chosen == true,
                    "pin editor should emphasize Apply and identify the active tool")
        try renderSynthetic(edit, rect: edit.bounds, name: "edit")
        space(edit.window!)
        try require(view(CapturePin.self) === pin && pin.borderless && pin.window?.frame == expected &&
                    pin.window?.alphaValue == 0.65 && pixels(pin.image) != pixels(output), "edit lost original pin state")
        pin.zoom(1.25)
        let enlarged = pin.window!.frame
        try press(.annotate, pin)
        let again = view(CaptureViewer.self)!
        try require(pictureFrame(again) == enlarged, "zoomed pin moved for editing")
        try press(.undo, again)
        try require(pixels(again.canvas.output()!) == bothNumbers, "reopened history flattened")
        try press(.close, again)
        try require(pin.window?.frame == enlarged && pixels(pin.image) != bothNumbers, "cancel changed pin")
        let right = ClipboardShortcut(enabled: true, keyCode: 124, modifiers: 0)
        let oldX = pin.window!.frame.minX + pin.imageRect.minX
        try require(pin.nudge(right), "right arrow did not move pin")
        let newX = pin.window!.frame.minX + pin.imageRect.minX
        try require(abs((newX - oldX) * pin.window!.backingScaleFactor - 1) < 0.001, "nudge must be one pixel")
        let screen = pin.window!.screen!
        let oversize = screen.frame.insetBy(dx: -180, dy: -120)
        let huge = CaptureViewer(image: original, screen: screen, sourceFrame: oversize, editing: true) { _ in }
        try require(huge.anchor == screen.frame && huge.canvas.visibleRect.origin == CGPoint(x: 180, y: 120),
                    "oversize editor changed pixel origin or allocated an off-screen host")
        try press(.copy, pin)
        try require(copy === pin.image && pin.window!.isVisible, "cancel or copy lost the updated pin")
        try press(.close, pin)
        print("PASS text, shapes, numbering, undo, original-size export and in-place pin updates")
    }

    static func checkScrollExclusion(_ source: CaptureScreenSource, controls: Set<CGWindowID>,
                                     stale: SCShareableContent) async throws {
        // Reproduce WindowServer lag deterministically, even on a warm run.
        let current = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try require(controls.count == 2 && controls.isDisjoint(with: stale.windows.map(\.windowID)),
                    "expected a snapshot from before the scroll panels opened")
        var lookups = 0
        _ = try await source.scrollFilter(excluding: controls) {
            lookups += 1
            return lookups == 1 ? stale : current
        }
        try require(lookups == 2, "did not recover on the first complete snapshot")
        lookups = 0
        do {
            _ = try await source.scrollFilter(excluding: controls) {
                lookups += 1
                return stale
            }
            throw Failure(reason: "created a live filter without excluding the controls")
        } catch CaptureError.exclusion {}
        try require(lookups == 5, "incomplete window list retry count")
        let cancelled = Task {
            _ = try await source.scrollFilter(excluding: controls) {
                withUnsafeCurrentTask { $0?.cancel() }
                return current
            }
            return true
        }
        do {
            _ = try await cancelled.value
            throw Failure(reason: "cancelled capture created a filter")
        } catch is CancellationError {}
        print("PASS delayed and missing scroll windows, bounded retry and cancellation")
    }

    static func real(_ stub: CaptureStub, _ screen: NSScreen) async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = CommandLine.arguments.contains("--grayscale") ? ["--fixture", "--grayscale"] : ["--fixture"]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        defer {
            try? input.fileHandleForWriting.close()
            process.waitUntilExit()
        }
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        guard let id = UInt32(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw Failure(reason: "fixture window missing")
        }
        try await Task.sleep(for: .milliseconds(400))
        let live = CaptureScreenSource(screen: screen)
        stub.live = live
        let window = try await live.window(id)
        let scale = screen.backingScaleFactor
        try require(window.width == Int(352 * scale) && window.height == Int(264 * scale), "window pixel size")
        func visibleFixture() async throws -> CaptureTarget {
            // Another app can briefly cover a normal-level window while the
            // fixture launches. Re-order just our fixture, never other apps.
            for attempt in 0...3 {
                do { return try await checkDesktop(live, id: id, window: window, screen: screen) }
                catch let error as Failure {
                    if attempt == 3 { throw error }
                    try input.fileHandleForWriting.write(contentsOf: Data("0\n".utf8))
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
            throw Failure(reason: "fixture visibility")
        }
        let original = try await visibleFixture()
        if #available(macOS 14, *) {
            try await comparePinnedFixture(screen, fixture: original, image: window)
        }
        print("PASS real desktop crop without pin")
        let session = CaptureSession { _ in stub }
        var activity = [Bool](), copy: CGImage?
        session.onActivity = { activity.append($0) }
        session.onCopy = { copy = $0; return true }
        session.show(stub.image.cropping(to: CGRect(x: 0, y: 0, width: 320, height: 260))!)
        try press(.pin, view(CaptureViewer.self)!)
        let pin = view(CapturePin.self)!
        try await Task.sleep(for: .milliseconds(150))
        // Check only the generated pin. It must be present in both the
        // frozen desktop and the list of selectable floating windows.
        let pinID = CGWindowID(pin.window!.windowNumber)
        let pinImage = try await live.window(pinID)
        let pinTarget = try await checkDesktop(live, id: pinID, window: pinImage, screen: screen)
        try require(pin.window!.isVisible && pinTarget.rect.intersects(original.rect), "missing visible pin")
        stub.target = pinTarget
        session.start(.window)
        try await wait("missing window mode") { view(CaptureOverlay.self) != nil }
        select(CGRect(x: pinTarget.rect.midX, y: pinTarget.rect.midY, width: 0, height: 0), in: view(CaptureOverlay.self)!)
        func preview() -> CaptureViewer? {
            view(CaptureViewer.self)
        }
        try await wait("missing real window preview") { preview() != nil }
        try press(.copy, preview()!)
        try require(copy.map { pixels($0) == pixels(pinImage) } == true, "self-window copy changed pixels")
        try require(pin.window!.isVisible, "self-window capture hid the pin")
        try press(.close, pin)
        print("PASS real desktop, floating self-window selection and copy at \(Int(scale))x")

        let fixture = try await visibleFixture()
        stub.target = fixture
        session.start(.area)
        try await wait("missing scroll selector") { view(CaptureOverlay.self) != nil }
        let overlay = view(CaptureOverlay.self)!
        let rect = fixture.rect.insetBy(dx: 21, dy: 23)
        select(rect, in: overlay)
        let beforeScroll = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try press(.scroll, overlay)
        let hud = view(CaptureScrollHUD.self)!
        try await wait("stream first frame") { button(.finish, hud)?.isEnabled == true }
        try require(view(CaptureGuide.self)?.window?.ignoresMouseEvents == true, "guide intercepts scroll")
        try require(stub.region?.pixels.width == rect.width * scale, "stream pixel width")
        try await checkScrollExclusion(live, controls: stub.scrollControls, stale: beforeScroll)
        // Deliberately intersect the captured region to exercise actual exclusion.
        hud.window?.setFrameOrigin(CGPoint(x: screen.frame.minX + rect.minX, y: screen.frame.minY + rect.minY))
        func move(_ y: Int) throws {
            try input.fileHandleForWriting.write(contentsOf: Data("\(y)\n".utf8))
        }
        func heightIs(_ h: Int) -> Bool {
            find(NSTextField.self, in: hud).contains { $0.stringValue.hasSuffix("× \(h) px") }
        }
        try move(42)
        try await wait("real scroll append") { heightIs(Int((rect.height + 42) * scale)) }
        try move(18)
        try await wait("upward scroll must be rejected") {
            find(NSTextField.self, in: hud).contains { $0.stringValue.contains("未对齐") }
        }
        try require(heightIs(Int((rect.height + 42) * scale)), "unreliable append changed the image")
        try move(95)
        try await wait("second append") { heightIs(Int((rect.height + 95) * scale)) }
        try press(.undo, hud)
        try await wait("undo and pause") { heightIs(Int((rect.height + 42) * scale)) && button(.resume, hud) != nil }
        try require(!hud.canUndo, "undo exceeded the single rollback tail")
        try move(42)
        try await Task.sleep(for: .milliseconds(220))
        try press(.resume, hud)
        try await Task.sleep(for: .milliseconds(450))
        try move(84)
        try await wait("resume and append") { heightIs(Int((rect.height + 84) * scale)) }
        try press(.finish, hud)
        try await wait("missing scroll result") { view(CaptureScrollHUD.self) == nil }
        try press(.copy, preview()!)
        guard let final = copy, let region = stub.region else { throw Failure(reason: "no scroll result") }
        let inset = CGRect(x: 21 * scale, y: 23 * scale, width: region.pixels.width, height: region.pixels.height)
        let first = window.cropping(to: inset)!
        let last = try await live.window(id).cropping(to: inset)!
        let end = CGRect(x: 0, y: 84 * scale, width: inset.width, height: inset.height)
        try require(final.height == Int(end.maxY) && final.width == Int(end.width), "final dimensions")
        try require(matches(final.cropping(to: CGRect(origin: .zero, size: inset.size))!, first) &&
                    matches(final.cropping(to: end)!, last), "scroll pixels, orientation or UI exclusion")
        try require(activity == [true, false, true, false, true, false] && !session.isActive && stub.liveFailure == nil,
                    "live session cleanup")
        print("PASS real SCStream crop, verified pixels, append, rejection, undo, resume, finish and cleanup")
    }

    // Limit the comparison to the generated fixture and our own pin only.
    // Include a ring of surrounding pixels so a border or shadow is detectable.
    @available(macOS 14, *)
    static func comparePinnedFixture(_ screen: NSScreen, fixture: CaptureTarget, image: CGImage) async throws {
        let scale = screen.backingScaleFactor
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        var inset = fixture.rect.insetBy(dx: 40, dy: 35)
        inset.origin.x += 1 / scale
        inset.size.width -= 1 / scale
        inset.size.height -= 1 / scale
        let original = image.cropping(to: CGRect(x: 40 * scale + 1, y: 35 * scale + 1, width: inset.width * scale,
                                                  height: inset.height * scale))!
        let absolute = inset.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let pin = CapturePin(image: original, screen: screen, source: absolute)
        let panel = CapturePanel(frame: pin.frame, view: pin)
        defer { panel.close() }
        func snapshot(includingPin: Bool) async throws -> CGImage {
            let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let windows = list.windows.filter { $0.windowID == fixture.id ||
                (includingPin && $0.windowID == UInt32(panel.windowNumber) && $0.owningApplication?.processID == getpid()) }
            guard let display = list.displays.first(where: { $0.displayID == number?.uint32Value }),
                  windows.count == (includingPin ? 2 : 1) else { throw Failure(reason: "pin fixture lookup") }
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.colorSpaceName = CGColorSpace.sRGB
            config.sourceRect = CGRect(x: fixture.rect.minX, y: screen.frame.height - fixture.rect.maxY,
                                       width: fixture.rect.width, height: fixture.rect.height)
            config.width = image.width
            config.height = image.height
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, including: windows),
                                                              configuration: config)
        }
        let before = try await snapshot(includingPin: false)
        panel.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(140))
        let framed = try await snapshot(includingPin: true)
        try require(!matches(before, framed), "default border is invisible")
        let menu = pin.actionsMenu()
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "无边框"))
        try await Task.sleep(for: .milliseconds(140))
        let after = try await snapshot(includingPin: true)
        try require(matches(before, after), "composited pin or surrounding pixels differ")
        let difference = zip(pixels(before), pixels(after)).map { abs(Int($0) - Int($1)) }.max()!
        panel.setFrameOrigin(CGPoint(x: absolute.minX + 8, y: absolute.minY))
        try await Task.sleep(for: .milliseconds(100))
        let moved = try await snapshot(includingPin: true)
        try require(!matches(before, moved), "comparison did not actually include the pin")
        pin.adjustOpacity(50)
        try await Task.sleep(for: .milliseconds(100))
        let blended = try await snapshot(includingPin: true)
        // The compositor can blend in a different color space. Check that
        // both layers contribute, without assuming linear sRGB channel values.
        let base = pixels(before), opaque = pixels(moved), half = pixels(blended)
        var changed = 0, intermediate = 0
        for index in base.indices {
            let lo = min(base[index], opaque[index])
            let hi = max(base[index], opaque[index])
            if hi - lo < 32 { continue }
            changed += 1
            if half[index] > lo + 3 && half[index] < hi - 3 { intermediate += 1 }
        }
        try require(changed > 0 && intermediate * 10 >= changed * 9, "composited opacity")
        print("PASS live 50% opacity over the generated page")
        print("PASS live composited pin and surrounding pixels, maximum channel delta", difference)
    }

    static func checkDesktop(_ live: CaptureScreenSource, id: UInt32, window: CGImage, screen: NSScreen) async throws -> CaptureTarget {
        let (desktop, targets) = try await live.desktop()
        guard let target = targets.first(where: { $0.id == id }) else { throw Failure(reason: "fixture not selectable") }
        let bounds = CGRect(origin: .zero, size: screen.frame.size)
        let inset = target.rect.insetBy(dx: 8, dy: 8)
        let region = CaptureRegion(inset, in: bounds, image: desktop)
        let windowRect = CaptureRegion(inset, in: target.rect, image: window)
        guard let crop = desktop.cropping(to: region.pixels), let expected = window.cropping(to: windowRect.pixels)
        else { throw Failure(reason: "crop bounds") }
        if !matches(crop, expected) {
            let mismatched = zip(pixels(crop), pixels(expected)).filter { abs(Int($0) - Int($1)) > 6 }.count
            throw Failure(reason: "desktop crop differs or fixture occluded (\(mismatched) components)")
        }
        return target
    }

    // Display compositing and independent-window capture round colors
    // differently. Keep the comparison per component, never a global average.
    static func matches(_ a: CGImage, _ b: CGImage) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        return zip(pixels(a), pixels(b)).allSatisfy { abs(Int($0) - Int($1)) <= 6 }
    }
}
