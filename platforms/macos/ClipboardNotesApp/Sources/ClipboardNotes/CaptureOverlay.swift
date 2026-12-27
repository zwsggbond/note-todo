import AppKit

final class CaptureOverlay: NSView {
    private let image: CGImage
    private let backdrop: CaptureBackdrop
    private(set) var mode: CaptureSession.Mode
    private let targets: [CaptureTarget]
    private let safe: CGRect
    private var hover: CaptureTarget?
    private(set) var selection: CGRect?
    private var origin: CGPoint?
    private var initial: CGRect?
    private var edge: CGPoint?
    private let hint = CapturePlate.label("", size: 13)
    private let prompt = CapturePlate(frame: .zero)
    private(set) var bar: CaptureBar!
    var selectingText = false {
        didSet {
            bar.isHidden = selectingText
            updateBackdrop()
            window?.invalidateCursorRects(for: self)
        }
    }
    var action: ((CaptureAction) -> Void)?
    var chooseWindow: ((CaptureTarget) -> Void)?
    private var tracking: NSTrackingArea?

    init(image: CGImage, mode: CaptureSession.Mode, targets: [CaptureTarget], screen: NSScreen) {
        self.image = image
        self.mode = mode
        self.targets = targets
        safe = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY).insetBy(dx: 10, dy: 10)
        let frame = CGRect(origin: .zero, size: screen.frame.size)
        backdrop = CaptureBackdrop(image: image, frame: frame, ratio: screen.backingScaleFactor)
        super.init(frame: frame)
        addSubview(backdrop)
        let compact = safe.width < 620
        bar = CaptureBar([.annotate, .scroll, .selectText, .text, .pin, .save, .copy, .close], compact: compact) { [weak self] in
            self?.action?($0)
        }
        addSubview(bar)
        addSubview(prompt)
        prompt.addSubview(hint)
        let options = CaptureBar([.area, .window, .screen, .close], compact: compact) { [weak self] in
            self?.action?($0)
        }
        prompt.addSubview(options)
        prompt.frame.size = CGSize(width: max(options.frame.width, min(safe.width, 330)), height: 76)
        hint.frame = CGRect(x: 8, y: 46, width: prompt.frame.width - 16, height: 18)
        options.frame.origin = CGPoint(x: (prompt.frame.width - options.frame.width) / 2, y: 2)
        prompt.frame.origin = CGPoint(x: safe.midX - prompt.frame.width / 2, y: safe.maxY - prompt.frame.height - 8)
        selectMode(mode)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func selectMode(_ newMode: CaptureSession.Mode) {
        mode = newMode
        selection = mode == .screen ? bounds : nil
        hover = nil
        let close = CaptureKeyMap.shared.labels([.close, .closeWindow]).components(separatedBy: " / ").first ?? ""
        let toggle = CaptureKeyMap.shared.labels([.switchMode])
        hint.stringValue = switch mode {
        case .area: "拖动框选  ·  单击截窗口" + (close.isEmpty ? "" : "  ·  " + close + " 取消")
        case .window: "单击选择窗口" + (toggle.isEmpty ? "" : "  ·  " + toggle + " 切换框选")
        case .pin: "拖动框选或单击窗口，直接贴到桌面"
        case .scroll: "框选滚动区域，松开后开始长截图"
        case .text: "拖动框选或单击窗口，直接提取文字"
        case .screen: ""
        }
        updateControls()
    }

    var region: CaptureRegion? { selection.map { CaptureRegion($0, in: bounds, image: image) } }

    func selectedImage(borrowing: Bool = false) -> CGImage? {
        guard let region else { return nil }
        if selection == bounds { return image }
        if borrowing { return image.cropping(to: region.pixels) }
        // CGImage.cropping shares the desktop provider. A small permanent pin
        // or pending OCR request must not keep the entire desktop in memory.
        guard let crop = image.cropping(to: region.pixels),
              let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.setBlendMode(.copy)
        ctx.draw(crop, in: CGRect(origin: .zero, size: region.pixels.size))
        return ctx.makeImage()
    }

    private func updateControls() {
        bar.isHidden = selection == nil || origin != nil
        prompt.isHidden = selection != nil || origin != nil
        if let rect = selection {
            let below = rect.minY - bar.frame.height - 12
            let above = rect.maxY + 12
            let y = below >= safe.minY ? below : (above + bar.frame.height <= safe.maxY ? above : safe.minY)
            let x = rect.width < bar.frame.width || rect == bounds ? rect.midX - bar.frame.width / 2 : rect.maxX - bar.frame.width
            bar.frame = CGRect(origin: CGPoint(x: x, y: y), size: bar.frame.size).captureClamped(to: safe).integral
        }
        updateBackdrop()
        window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == .window ? .pointingHand : .crosshair)
        if !selectingText, let selection, selection != bounds { addCursorRect(selection, cursor: .openHand) }
        for view in [bar!, prompt] where !view.isHidden { addCursorRect(view.frame, cursor: .arrow) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard selection == nil, origin == nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        let target = targets.first { $0.rect.contains(p) }
        if target?.id != hover?.id { hover = target; updateBackdrop() }
    }

    override func rightMouseDown(with event: NSEvent) { action?(.close) }

    static let handles: [CGPoint] = [
        CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 0.5),
        CGPoint(x: 1, y: 1), CGPoint(x: 0.5, y: 1), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0.5)
    ]

    private func point(_ handle: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + handle.x * rect.width, y: rect.minY + handle.y * rect.height)
    }

    override func mouseDown(with event: NSEvent) {
        guard !selectingText else { return }
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, selection?.contains(p) == true { action?(.copy); return }
        origin = p
        initial = selection
        edge = nil
        if let selection, selection != bounds {
            edge = Self.handles.first {
                let anchor = point($0, in: selection)
                return abs(p.x - anchor.x) <= 6 && abs(p.y - anchor.y) <= 6
            }
        }
        hover = nil
        updateControls()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin, mode != .window else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - origin.x, dy = p.y - origin.y
        if let initial, let edge {
            let x0 = edge.x == 0 ? initial.minX + dx : initial.minX
            let y0 = edge.y == 0 ? initial.minY + dy : initial.minY
            let x1 = edge.x == 1 ? initial.maxX + dx : initial.maxX
            let y1 = edge.y == 1 ? initial.maxY + dy : initial.maxY
            selection = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).standardized.intersection(bounds)
        } else if let initial, initial != bounds, initial.contains(origin) {
            selection = initial.offsetBy(dx: dx, dy: dy).captureClamped(to: bounds)
        } else {
            selection = CGRect(origin: origin, size: CGSize(width: dx, height: dy)).standardized.intersection(bounds)
        }
        updateBackdrop()
    }

    override func mouseUp(with event: NSEvent) {
        guard let origin else { return }
        let p = convert(event.locationInWindow, from: nil)
        let click = abs(p.x - origin.x) < 2 && abs(p.y - origin.y) < 2
        if !click { mouseDragged(with: event) }
        self.origin = nil
        if mode == .scroll && click && initial == nil {
            selection = nil
            updateControls()
            return
        }
        if mode == .window || (click && initial == nil) {
            selection = nil
            updateControls()
            if let target = targets.first(where: { $0.rect.contains(p) }) { chooseWindow?(target) }
            return
        }
        if click { selection = initial }
        if let selection, selection.width < 2 || selection.height < 2 { self.selection = nil }
        updateControls()
        guard selection != nil else { return }
        switch mode {
        case .text: action?(.text)
        case .pin: action?(.pin)
        case .scroll: action?(.scroll)
        default: break
        }
    }

    private func updateBackdrop() {
        let rect = selection ?? hover?.rect
        let label = hover?.name ?? region.map { "\(Int($0.pixels.width)) × \(Int($0.pixels.height)) px" }
        backdrop.update(rect, label: label, showHandles: !selectingText && selection != nil && rect != bounds && origin == nil,
                        safe: safe, avoiding: bar.isHidden ? nil : bar.frame)
    }
}
