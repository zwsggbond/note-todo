import AppKit
import ClipboardNotesCore

final class TextPage {
    private let handle: OpaquePointer
    private(set) var hasSelection = false

    init(_ lines: [OfflineText.Line]) {
        handle = cbn_ocr_new()
        for line in lines {
            let b = line.box
            let box = CbnOcrRect(x: b.minX, y: b.minY, width: b.width, height: b.height)
            var offset = 0
            let stops = zip(line.text, line.edges).map { character, x in
                offset += character.utf8.count
                return CbnOcrStop(end: offset, right: x)
            }
            stops.withUnsafeBufferPointer {
                cbn_ocr_add(handle, line.text, box, $0.baseAddress, $0.count)
            }
        }
        cbn_ocr_finish(handle)
    }

    deinit { cbn_ocr_free(handle) }

    func text(selected: Bool = false) -> String? {
        guard let value = cbn_ocr_text(handle, selected ? 1 : 0) else { return nil }
        defer { cbn_free_string(value) }
        return String(cString: value)
    }

    func select(from: CGPoint = .zero, to: CGPoint = .zero, action: UInt32) {
        hasSelection = cbn_ocr_select(handle, from.x, from.y, to.x, to.y, action) > 0
    }

    func forEachHighlight(_ body: (CGRect) -> Void) {
        var count = 0
        let data = cbn_ocr_highlights(handle, &count)
        for rect in UnsafeBufferPointer(start: data, count: count) {
            body(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        }
    }
}

/// A transparent hit target above the frozen selection or scrollable canvas.
/// It owns only text and positions after inference, never an image or window.
@MainActor final class CaptureText: NSView {
    private let pixels: CGSize
    private var work: Task<Void, Never>?
    var isProcessing: Bool { work != nil }
    private var anchor: CGPoint?
    private(set) var page: TextPage?
    private let bar = CapturePlate(frame: .zero)
    private let status = CapturePlate.label("正在识别…")
    private weak var dock: NSView?
    private let copyButton: CaptureButton
    private let allText: CaptureButton
    var write: ((String) -> Bool)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(_ image: CGImage, over host: NSView, rect: CGRect, replacing dock: NSView,
         invoke: @escaping (CaptureAction) -> Void) {
        pixels = CGSize(width: image.width, height: image.height)
        self.dock = dock
        allText = CaptureButton(.text, compact: false, invoke: invoke)
        copyButton = CaptureButton(.copy, compact: false, invoke: invoke)
        super.init(frame: rect)
        if let overlay = host as? CaptureOverlay {
            overlay.selectingText = true
        } else {
            autoresizingMask = [.width, .height]
            dock.isHidden = true
        }
        host.addSubview(self)
        let back = CaptureButton(.selectText, compact: true, invoke: invoke)
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.setAccessibilityLabel("返回截图")
        back.toolTip = "返回截图"
        bar.addSubview(back)
        bar.addSubview(status)
        bar.addSubview(allText)
        allText.isEnabled = false
        bar.addSubview(copyButton)
        dock.superview?.addSubview(bar)
        back.frame.origin = CGPoint(x: 6, y: 6)
        copyButton.isEnabled = false
        updateCopyTitle()
        positionBar()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("原图选字，拖选后复制")
        work = Task { [weak self] in
            defer { self?.work = nil }
            do {
                let lines = try await OfflineText.shared.recognize(.capture(image))
                try Task.checkCancellation()
                guard let self else { return }
                page = TextPage(lines)
                copyButton.isEnabled = true
                allText.isEnabled = true
                status.stringValue = "拖选文字后复制"
                window?.invalidateCursorRects(for: self)
            } catch is CancellationError {
                return
            } catch {
                self?.status.stringValue = "未能识别文字"
                self?.status.toolTip = error.localizedDescription
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func positionBar() {
        guard let dock, let host = dock.superview else { return }
        let width = min(366, host.bounds.width)
        bar.frame = CGRect(x: dock.frame.midX - width / 2, y: dock.frame.minY, width: width, height: 42)
            .captureClamped(to: host.bounds).integral
        copyButton.frame = NSRect(x: width - 100, y: 6, width: 94, height: 30)
        allText.frame = NSRect(x: width - 200, y: 6, width: 94, height: 30)
        status.frame = NSRect(x: 40, y: 12, width: max(0, width - 244), height: 18)
    }

    func stop() {
        (window as? CapturePanel)?.textSelection = nil
        (window?.contentView as? CaptureViewer)?.textSelection = nil
        work?.cancel()
        work = nil
        page = nil
        bar.removeFromSuperview()
        dock?.isHidden = false
        (superview as? CaptureOverlay)?.selectingText = false
        removeFromSuperview()
    }

    override func resetCursorRects() {
        if page != nil { addCursorRect(visibleRect, cursor: .iBeam) }
    }

    private func pixel(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x * pixels.width / bounds.width, y: p.y * pixels.height / bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let sx = bounds.width / pixels.width, sy = bounds.height / pixels.height
        CapturePlate.blue.withAlphaComponent(0.30).setFill()
        page?.forEachHighlight { r in
            let rect = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy)
            if rect.intersects(dirtyRect) { NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2).fill() }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let page else { return }
        let p = pixel(event)
        page.select(from: p, to: p, action: event.clickCount > 1 ? 1 : 0)
        anchor = page.hasSelection && event.clickCount == 1 ? p : nil
        updateCopyTitle()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        if enclosingScrollView != nil { autoscroll(with: event) }
        page?.select(from: anchor, to: pixel(event), action: 0)
        updateCopyTitle()
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

    override func selectAll(_ sender: Any?) {
        page?.select(action: 2)
        updateCopyTitle()
    }

    private func updateCopyTitle() {
        needsDisplay = true
        let selected = page?.hasSelection == true
        let title = selected ? "复制选中" : "复制全部"
        if copyButton.title != title {
            copyButton.title = title
            copyButton.setAccessibilityLabel(title)
        }
        if page != nil { status.stringValue = selected ? "已选中文字" : "拖选文字后复制" }
    }

    @objc func copy(_ sender: Any?) {
        guard let page, let text = page.text(selected: page.hasSelection) else { return }
        status.stringValue = write?(text) == true ? "已复制文字" : "复制失败，请重试"
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let page else { return nil }
        let menu = NSMenu()
        let title = page.hasSelection ? "复制选中" : "复制全部"
        menu.addItem(withTitle: title, action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "全选文字", action: #selector(selectAll(_:)), keyEquivalent: "").target = self
        return menu
    }
}
