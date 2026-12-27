import AppKit

@main
struct ClipboardPermissionChecks {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let originalApplication = NSWorkspace.shared.frontmostApplication
        defer { originalApplication?.activate(options: []) }

        var granted = false
        var checks = 0
        var queries: [String] = []
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                      isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
        for y in 0..<2 {
            for x in 0..<2 { bitmap.setColor(NSColor(deviceRed: 0.2, green: 0.4, blue: 0.8, alpha: 1), atX: x, y: y) }
        }
        let imageData = bitmap.representation(using: .png, properties: [:])!
        let entries = [
            HistoryItem(id: "one", content: "first", preview: "first", timestamp: Date(), isFavorite: false, kind: "text"),
            HistoryItem(id: "two", content: "second", preview: "second", timestamp: Date(), isFavorite: false, kind: "text"),
            HistoryItem(id: "image", content: imageData.base64EncodedString(), preview: "图片", timestamp: Date(),
                                isFavorite: false, kind: "image")
        ]
        var results: [HistoryItem]? = entries
        let panel = ClipboardQuickPanel(search: { query in
            queries.append(query)
            return results
        }, pasteboard: pasteboard, canPostKeyboardEvents: {
            checks += 1
            return granted
        })
        defer { panel.dismiss(returnFocus: false) }
        panel.show()
        let views = descendants(of: panel.contentView!)
        let permissionButton = views.compactMap { $0 as? NSButton }.first { $0.title == "前往授权" }!
        let permissionRow = permissionButton.superview!
        let pasteButton = views.compactMap { $0 as? NSButton }.first { $0.title == "粘贴并返回 ↵" }!
        let status = views.compactMap { $0 as? NSTextField }.first { $0.stringValue.contains("条 ·") }!
        let table = views.compactMap { $0 as? NSTableView }.first!
        let search = views.compactMap { $0 as? NSSearchField }.first!

        precondition(!permissionRow.isHidden, "Denied permission must show the authorization row")
        precondition(table.numberOfRows == 3, "History must remain available without permission")
        let session = CaptureSession.shared
        session.show(bitmap.cgImage!)
        let preview = app.windows.compactMap { $0 as? CapturePanel }.first { $0.isVisible }!
        precondition(panel.isVisible && table.numberOfRows == 3 && preview.level > panel.level)
        preview.handleKey?(.close)
        panel.makeKey()
        precondition(!session.isActive && panel.isVisible && table.numberOfRows == 3)
        permissionButton.performClick(nil)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let help = panel.attachedSheet!
        let helpText = descendants(of: help.contentView!).compactMap { $0 as? NSTextField }.map(\.stringValue).joined()
        precondition(helpText.contains(Bundle.main.bundleURL.path), "Recovery must identify the running app, not another installed copy")
        precondition(helpText.contains("移除旧条目"), "Already-enabled but stale consent must have a recovery path")
        for (major, minor, title) in [(26, 5, "辅助功能"), (27, 2, "设备控制与数据访问"), (27, 3, "系统与 App 保护覆盖")] {
            let version = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
            precondition(ClipboardQuickPanel.permissionSettingsLocation(for: version).contains(title))
        }
        precondition(helpText.contains(ClipboardQuickPanel.permissionSettingsLocation(for: ProcessInfo.processInfo.operatingSystemVersion)))
        panel.endSheet(help, returnCode: .alertThirdButtonReturn)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        precondition(panel.isVisible, "Canceling permission help must preserve the clipboard panel")
        search.stringValue = "second"
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        pasteButton.performClick(nil)
        precondition(pasteboard.string(forType: .string) == "second", "Denied paste must still copy the selection")
        precondition(panel.isVisible && status.stringValue == "已复制，可手动 ⌘V 粘贴")
        let searchesBeforeGrant = queries.count

        granted = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        precondition(permissionRow.isHidden, "Returning after authorization must hide the entire permission row")
        precondition(!status.stringValue.contains("手动"), "The old denied-paste status must be cleared")
        precondition(search.stringValue == "second" && table.selectedRow == 1)
        precondition(queries.count == searchesBeforeGrant, "Permission refresh must not reload history")

        granted = false
        panel.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: panel))
        precondition(!permissionRow.isHidden, "Revocation must be reflected when the panel gains focus")
        granted = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.4))
        precondition(permissionRow.isHidden, "A visible panel must refresh without another click")

        let copyEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                        timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                        characters: "c", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        precondition(panel.performKeyEquivalent(with: copyEvent))
        search.selectText(nil)
        let fieldEditor = search.currentEditor() as! NSTextView
        fieldEditor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(fieldEditor.hasMarkedText())
        let beforeCompositionCopy = pasteboard.changeCount
        _ = panel.performKeyEquivalent(with: copyEvent)
        precondition(beforeCompositionCopy == pasteboard.changeCount, "Marked input must keep its own copy shortcut")
        fieldEditor.unmarkText()
        let copiedStatus = status.stringValue
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        precondition(status.stringValue == copiedStatus, "Permission checks must preserve unrelated copy feedback")

        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        precondition(panel.performKeyEquivalent(with: copyEvent))
        precondition(pasteboard.data(forType: .png) == imageData, "Image selection must copy PNG bytes, not base64 text")
        precondition(pasteboard.string(forType: .string) == nil, "Previous text must not leak into image copies")
        precondition(NSImage(pasteboard: pasteboard) != nil, "Other AppKit applications must be able to read the image")
        precondition(!ClipboardMonitor.write(content: "invalid-image", kind: "image", to: pasteboard))
        precondition(pasteboard.data(forType: .png) == imageData, "An invalid image must preserve the existing clipboard")

        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        results = Array(entries.dropFirst())
        NotificationCenter.default.post(name: .clipboardHistoryDeleted, object: nil)
        precondition(panel.performKeyEquivalent(with: copyEvent))
        precondition(table.selectedRow == 0 && pasteboard.string(forType: .string) == "second",
                     "Removing a preceding row must preserve the selected record")
        results = entries
        NotificationCenter.default.post(name: .clipboardFavoritesChanged, object: nil)
        precondition(table.selectedRow == 1, "Inserting a preceding row must preserve the selected record")
        results = [entries[0], entries[2]]
        NotificationCenter.default.post(name: .clipboardHistoryDeleted, object: nil)
        precondition(table.selectedRow == 1, "Deleting the selection must select its nearest surviving row")
        panel.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        precondition(table.selectedRow == 0, "A new search must select its first match")
        results = nil
        NotificationCenter.default.post(name: .clipboardFavoritesChanged, object: nil)
        let previousChange = pasteboard.changeCount
        precondition(table.numberOfRows == 0 && !pasteButton.isEnabled)
        precondition(panel.performKeyEquivalent(with: copyEvent) && pasteboard.changeCount == previousChange)
        results = entries

        panel.dismiss(returnFocus: false)
        let checksAfterDismiss = checks
        granted = false
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.4))
        precondition(checks == checksAfterDismiss, "A hidden panel must not poll permissions")
        panel.show()
        precondition(!permissionRow.isHidden, "Reopening must read current permission")
        granted = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.4))
        precondition(permissionRow.isHidden, "Reopening must resume permission observation")
        panel.close()
        let checksAfterClose = checks
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.4))
        precondition(checks == checksAfterClose, "Closing must stop permission observation")
        let monitor = ClipboardMonitor(pasteboard: pasteboard)
        var captured: [String] = []
        monitor.onNewContent = { text, _ in captured.append(text) }
        monitor.setPollInterval(0.2)
        monitor.start()
        monitor.togglePause()
        precondition(!monitor.isMonitoring)
        pasteboard.clearContents()
        pasteboard.setString("暂停期间", forType: .string)
        monitor.togglePause()
        precondition(monitor.isMonitoring)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        precondition(captured.isEmpty)
        pasteboard.clearContents()
        pasteboard.setString("恢复后的内容", forType: .string)
        monitor.setPollInterval(0.25)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        precondition(captured == ["恢复后的内容"])
        precondition(ClipboardMonitor.write(content: "应用自身复制", kind: "text", to: pasteboard))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        monitor.stop()
        precondition(captured.count == 1 && !monitor.isMonitoring)
        print("PASS: pause/resume, interval changes and own-write suppression on a private pasteboard")
        print("PASS: permission recovery/help, text/image copy, invalid-image preservation, state cleanup, and visible-only polling")
    }

    @MainActor
    private static func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
}
