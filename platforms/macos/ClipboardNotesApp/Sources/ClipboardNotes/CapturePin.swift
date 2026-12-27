import AppKit
import Carbon
import ImageIO

/// A pin keeps the rendered image and optional editable history. No preview plate or scroll view
/// participates in drawing, hit testing, or determining the size of this window.
@MainActor
final class CapturePin: NSView {
    private(set) var image: CGImage
    private(set) var history: CaptureHistory?
    private(set) var expandedScale: CGFloat?
    private let rim = CALayer()
    private(set) var borderless = false
    private let natural: CGSize
    private let picture = CALayer()
    var imageRect: CGRect { picture.frame }
    private var scale: CGFloat = 1
    private var opacityRemainder: CGFloat = 0

    // User-invoked only. This path never starts screen capture or clipboard history.
    static func clipboardImage(_ board: NSPasteboard, ratio: CGFloat) -> CGImage? {
        if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            guard data.count <= 128 * 1024 * 1024,
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = properties[kCGImagePropertyPixelWidth] as? Int,
                  let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0, w <= 16_000_000 / h,
                  let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format) else { return nil }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(rect)
            ctx.draw(bitmap, in: rect)
            return ctx.makeImage()
        }
        guard let string = board.string(forType: .string), string.utf16.count <= 4096,
              !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let text = string as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16 * ratio), .foregroundColor: NSColor.black]
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let width = 520 * ratio, pad = 16 * ratio
        let measured = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                         options: options, attributes: attrs)
        let w = Int(ceil(min(width, measured.width + 2) + pad * 2)), h = Int(ceil(measured.height + pad * 2))
        guard h <= 16384, w <= 16_000_000 / h,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(rect)
        ctx.translateBy(x: 0, y: rect.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        text.draw(with: rect.insetBy(dx: pad, dy: pad), options: options, attributes: attrs)
        return ctx.makeImage()
    }

    init(image: CGImage, screen: NSScreen, source: CGRect?) {
        self.image = image
        natural = CGSize(width: CGFloat(image.width) / screen.backingScaleFactor,
                         height: CGFloat(image.height) / screen.backingScaleFactor)
        let fits = natural.width <= screen.frame.width && natural.height <= screen.frame.height
        let area = fits ? screen.frame : screen.visibleFrame
        scale = min(1, area.width / natural.width, area.height / natural.height)
        let size = CGSize(width: natural.width * scale, height: natural.height * scale)
        let center = source.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: area.midX, y: area.midY)
        let frame = Self.frame(size, center: center, screen: screen).captureClamped(to: area)
        // AppKit rounds window frames to points. Keep fractional Retina
        // edges on a separate image layer inside the transparent host.
        super.init(frame: frame.integral)
        // A layer-hosting view keeps the same image across resizes. Never
        // resample a full bitmap on the main thread for a wheel event.
        let surface = CALayer()
        surface.contentsScale = screen.backingScaleFactor
        surface.masksToBounds = true
        picture.contents = image
        picture.contentsScale = screen.backingScaleFactor
        picture.contentsGravity = .resize
        picture.magnificationFilter = .nearest
        picture.minificationFilter = .linear
        picture.frame = frame.offsetBy(dx: -frame.integral.minX, dy: -frame.integral.minY)
        // Draw inside the image so hiding the rim never moves or resamples a pixel.
        rim.frame = picture.bounds
        rim.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        rim.borderWidth = 2
        rim.borderColor = CapturePlate.accent.cgColor
        picture.addSublayer(rim)
        surface.addSublayer(picture)
        layer = surface
        wantsLayer = true
        refreshBorder()
        setAccessibilityLabel("桌面贴图，右键标注或切换无边框，双击关闭")
    }

    required init?(coder: NSCoder) { fatalError() }

    func replaceImage(_ updated: CGImage, history: CaptureHistory?) {
        self.history = history?.hasEdits == true ? history : nil
        image = updated
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = updated
        CATransaction.commit()
    }

    @objc private func toggleBorder() {
        borderless.toggle()
        refreshBorder()
    }

    private func refreshBorder() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.borderColor = NSColor.black.withAlphaComponent(0.65).cgColor
        picture.borderWidth = borderless ? 0 : 0.5
        rim.isHidden = borderless
        CATransaction.commit()
        toolTip = borderless ? nil : "右键标注或切换无边框 · ⇧ 双击切换缩略图 · 双击关闭"
    }

    private static func frame(_ size: CGSize, center: CGPoint, screen: NSScreen) -> CGRect {
        let ratio = screen.backingScaleFactor
        func align(_ value: CGFloat) -> CGFloat { (value * ratio).rounded() / ratio }
        return CGRect(x: align(center.x - size.width / 2), y: align(center.y - size.height / 2),
                      width: max(1, align(size.width)), height: max(1, align(size.height)))
    }

    private func invoke(_ action: CaptureAction) { (window as? CapturePanel)?.handleKey?(action) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        window.makeKey()
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
        } else if event.clickCount == 2 {
            if event.modifierFlags.contains(.shift) { toggleThumbnail() }
            else { invoke(.close) }
        } else {
            window.performDrag(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { originalSize() } else { super.otherMouseDown(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeKey()
        NSMenu.popUpContextMenu(actionsMenu(), with: event, for: self)
    }

    private var opacity: Int { Int(((window?.alphaValue ?? 1) * 100).rounded()) }

    func adjustOpacity(_ percent: Int) {
        window?.alphaValue = CGFloat(min(100, max(10, percent))) / 100
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        let delta = event.scrollingDeltaY
        if !event.modifierFlags.isDisjoint(with: [.command, .control]) {
            opacityRemainder += event.hasPreciseScrollingDeltas ? delta / 8 : delta
            let steps = Int(opacityRemainder)
            opacityRemainder -= CGFloat(steps)
            if steps != 0 { adjustOpacity(opacity + 5 * steps) }
        } else {
            opacityRemainder = 0
            let gain: CGFloat = event.hasPreciseScrollingDeltas ? 0.008 : 0.10
            zoom(exp(max(-0.25, min(0.25, delta * gain))), anchor: event.locationInWindow)
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(1 + event.magnification, anchor: event.locationInWindow)
    }

    func zoom(_ factor: CGFloat, anchor: CGPoint? = nil) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        expandedScale = nil
        let area = screen.visibleFrame
        let fit = min(1, area.width / natural.width, area.height / natural.height)
        let longest = max(natural.width, natural.height)
        let previous = picture.frame.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
        if factor == 0 {
            scale = fit
        } else {
            let minimum = min(fit, 32 / longest)
            let maximum = max(1, min(8, 16384 / (longest * screen.backingScaleFactor)))
            scale = min(maximum, max(minimum, scale * factor))
        }
        let size = CGSize(width: natural.width * scale, height: natural.height * scale)
        let pivot = anchor.map { CGPoint(x: $0.x - imageRect.minX, y: $0.y - imageRect.minY) }
            ?? CGPoint(x: previous.width / 2, y: previous.height / 2)
        let center = CGPoint(x: previous.minX + pivot.x + (0.5 - pivot.x / previous.width) * size.width,
                             y: previous.minY + pivot.y + (0.5 - pivot.y / previous.height) * size.height)
        var frame = Self.frame(size, center: center, screen: screen)
        if factor == 0 { frame = frame.captureClamped(to: area) }
        guard frame != previous else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        window.setFrame(frame.integral, display: false)
        picture.frame = frame.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        CATransaction.commit()
    }

    func nudge(_ shortcut: ClipboardShortcut) -> Bool {
        guard let window, shortcut.modifiers == 0 || shortcut.modifiers == UInt32(shiftKey) else { return false }
        let step: CGFloat = (shortcut.modifiers == 0 ? 1 : 10) / window.backingScaleFactor
        var origin = window.frame.origin
        switch Int(shortcut.keyCode) {
        case kVK_LeftArrow: origin.x -= step
        case kVK_RightArrow: origin.x += step
        case kVK_DownArrow: origin.y -= step
        case kVK_UpArrow: origin.y += step
        default: return false
        }
        let target = CGRect(origin: origin, size: window.frame.size)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(target) }) else { return true }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = imageRect.offsetBy(dx: target.minX, dy: target.minY)
        window.setFrame(rect.integral, display: false)
        picture.frame = rect.offsetBy(dx: -window.frame.minX, dy: -window.frame.minY)
        CATransaction.commit()
        return true
    }

    @objc func toggleThumbnail() {
        if let previous = expandedScale {
            zoom(previous / scale)
        } else {
            let previous = scale
            let longest = max(natural.width, natural.height)
            zoom(min(0.5, 144 / (longest * scale)))
            if scale < previous { expandedScale = previous }
        }
    }

    @objc private func originalSize() { zoom(1 / scale) }

    func actionsMenu() -> NSMenu {
        let menu = NSMenu()
        func item(_ name: String, _ selector: Selector) -> NSMenuItem {
            let entry = menu.addItem(withTitle: name, action: selector, keyEquivalent: "")
            entry.target = self
            return entry
        }
        func add(_ action: CaptureAction) {
            let entry = item(action.tip, #selector(runMenuAction(_:)))
            entry.representedObject = action.rawValue
        }
        item("无边框", #selector(toggleBorder)).state = borderless ? .on : .off
        add(.annotate)
        menu.addItem(.separator())
        add(.copy)
        add(.save)
        add(.text)
        menu.addItem(.separator())
        let opacityMenu = NSMenu()
        let heading = menu.addItem(withTitle: "不透明度    \(opacity)%", action: nil, keyEquivalent: "")
        heading.submenu = opacityMenu
        for percent in stride(from: 100, through: 10, by: -10) {
            let entry = opacityMenu.addItem(withTitle: "\(percent)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = percent
            entry.state = opacity == percent ? .on : .off
        }
        _ = item("原始大小", #selector(originalSize))
        add(.zoomIn)
        add(.zoomOut)
        add(.fit)
        _ = item((expandedScale == nil ? "缩略图" : "还原贴图") + "    ⇧ 双击", #selector(toggleThumbnail))
        menu.addItem(.separator())
        add(.close)
        return menu
    }

    @objc private func setOpacity(_ sender: NSMenuItem) { adjustOpacity(sender.tag) }
    @objc private func runMenuAction(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String, let action = CaptureAction(rawValue: name) else { return }
        invoke(action)
    }
}
