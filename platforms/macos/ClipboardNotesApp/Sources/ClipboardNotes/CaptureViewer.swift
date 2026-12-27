import AppKit

private final class CaptureViewport: NSScrollView {
    var zoom: ((CGFloat) -> Void)?
    var beforeScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        let fits = (documentView?.frame.height ?? 0) <= contentSize.height + 1
        if fits || event.modifierFlags.contains(.option) {
            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.10)
            if delta != 0 { zoom?(exp(min(0.25, max(-0.25, delta)))) }
        } else {
            beforeScroll?()
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) { zoom?(1 + event.magnification) }
}

/// The upper row shows tools. All swatches and weights are one click away.
private final class PenChoice: NSButton {
    let color: NSColor?
    let weight: CGFloat
    var selected = false { didSet { needsDisplay = true; setAccessibilityValue(selected) } }
    init(_ name: String, color: NSColor? = nil, weight: CGFloat = 1) {
        self.color = color
        self.weight = weight
        super.init(frame: CGRect(x: 0, y: 0, width: 24, height: 30))
        isBordered = false
        title = ""
        toolTip = name
        setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = color == nil ? 6 * weight : 14
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        func circle(_ diameter: CGFloat) -> NSBezierPath {
            NSBezierPath(ovalIn: CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2,
                                        width: diameter, height: diameter))
        }
        (color ?? CapturePlate.ink).setFill()
        circle(d).fill()
        if color != nil {
            NSColor.black.withAlphaComponent(0.18).setStroke()
            circle(d).stroke()
        }
        if selected || isHighlighted {
            let outline = color == .white ? CapturePlate.secondary : color ?? CapturePlate.blue
            outline.setStroke()
            let ring = circle(19)
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }
}

private final class CaptureDock: CapturePlate {
    var styleRowY: CGFloat = 0
    var dividerX: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        if (superview as? CaptureViewer)?.anchor != nil { super.draw(dirtyRect) }
        if bounds.height > 42 {
            Self.separator.setFill()
            NSRect(x: 10, y: styleRowY + 35, width: bounds.width - 20, height: 1).fill()
            NSRect(x: dividerX, y: styleRowY + 6, width: 1, height: 18).fill()
        }
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDragged(with event: NSEvent) {
        guard let host = superview else { return }
        frame = frame.offsetBy(dx: event.deltaX, dy: -event.deltaY).captureClamped(to: host.bounds)
    }
}

/// The scrollable preview retains its controls until the user pins or dismisses it.
final class CaptureViewer: CapturePlate {
    let canvas: CaptureCanvas
    private var tools: CaptureBar!
    private let dock = CaptureDock(frame: .zero)
    var actionDock: NSView { dock }
    weak var textSelection: CaptureText?
    private var choices: [PenChoice] = []
    private(set) var anchor: CGRect?
    private var anchoredImage: CGRect?
    private static let colors: [(String, NSColor)] = [
        ("红色", NSColor(srgbRed: 0.88, green: 0.13, blue: 0.18, alpha: 1)),
        ("蓝色", NSColor(srgbRed: 0.03, green: 0.39, blue: 0.91, alpha: 1)),
        ("绿色", NSColor(srgbRed: 0.0, green: 0.54, blue: 0.32, alpha: 1)),
        ("橙色", NSColor(srgbRed: 0.91, green: 0.38, blue: 0.02, alpha: 1)),
        ("黄色", NSColor(srgbRed: 1, green: 0.84, blue: 0.10, alpha: 1)),
        ("紫色", NSColor(srgbRed: 0.63, green: 0.32, blue: 0.95, alpha: 1)),
        ("黑色", .black), ("白色", .white)
    ]
    private var lastTool: CaptureAction = .write
    private var otherInk = CaptureViewer.colors[4].1
    private var editing: Bool { canvas.tool != nil }
    private let viewport = CaptureViewport()
    private let bar: CaptureBar
    private let caption = CapturePlate.label("")
    let sourceFrame: CGRect?
    private let natural: CGSize
    private var scale: CGFloat = 1
    var image: CGImage { canvas.image }

    init(image: CGImage, screen: NSScreen, sourceFrame: CGRect?, editing: Bool = false,
         updatingPin: Bool = false, borderless: Bool = false, history: CaptureHistory? = nil, action: @escaping (CaptureAction) -> Void) {
        self.sourceFrame = sourceFrame
        anchoredImage = editing ? sourceFrame : nil
        canvas = CaptureCanvas(image, ratio: screen.backingScaleFactor, ink: Self.colors[0].1, history: history)
        natural = CGSize(width: CGFloat(image.width) / screen.backingScaleFactor,
                         height: CGFloat(image.height) / screen.backingScaleFactor)
        let outputs: [CaptureAction] = updatingPin ? [.selectText, .text, .save, .copy, .close, .apply]
            : [.annotate, .selectText, .text, .pin, .save, .copy, .close]
        bar = CaptureBar(outputs, compact: editing || screen.visibleFrame.width < 555, invoke: action)
        super.init(frame: .zero)
        canvas.showBoundary = anchoredImage != nil && !borderless
        viewport.documentView = canvas
        viewport.drawsBackground = false
        viewport.scrollerStyle = .overlay
        viewport.autohidesScrollers = true
        viewport.hasVerticalScroller = true
        viewport.hasHorizontalScroller = true
        viewport.zoom = { [weak self] factor in self?.zoom(factor) }
        viewport.beforeScroll = { [weak self] in self?.canvas.endText() }
        addSubview(viewport)
        addSubview(caption)
        addSubview(dock)
        dock.addSubview(bar)
        tools = CaptureBar([.rectangle, .ellipse, .line, .arrow, .pencil, .marker, .mosaic, .eraser,
                            .write, .tick, .cross, .number, .ink, .undo, .redo],
                           compact: true) { [weak self] in self?.choose($0) }
        dock.addSubview(tools)
        choices = Self.colors.map { PenChoice($0.0, color: $0.1) }
        choices += [PenChoice("细", weight: 0.65), PenChoice("中"), PenChoice("粗", weight: 1.65)]
        for choice in choices {
            choice.target = self
            choice.action = #selector(selectStyle(_:))
            dock.addSubview(choice)
        }
        canvas.finishTool = { [weak self] in
            if updatingPin { action(.apply) }
            else if self?.editing == true { self?.toggleTools() }
        }
        canvas.edited = { [weak self] in self?.refreshTools() }
        if editing { canvas.tool = lastTool }
        caption.textColor = Self.secondary
        resize(screen: screen, fit: true)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }

    func toggleTools() {
        canvas.endText()
        canvas.tool = editing ? nil : lastTool
        if let screen = window?.screen ?? NSScreen.main { resize(screen: screen, fit: false) }
    }

    @objc private func selectStyle(_ button: PenChoice) {
        canvas.endText()
        if let color = button.color { canvas.ink = color }
        else { canvas.weight = button.weight }
        refreshTools()
    }

    func choose(_ action: CaptureAction) {
        let wasEditing = editing
        canvas.endText()
        switch action {
        case .undo: canvas.undoMark(); return
        case .redo: canvas.redoMark(); return
        case .ink:
            guard let button = tools.subviews.compactMap({ $0 as? CaptureButton }).first(where: { $0.command == .ink })
            else { return }
            let menu = NSMenu()
            for (i, color) in Self.colors.enumerated() {
                let item = menu.addItem(withTitle: color.0, action: #selector(selectInk(_:)), keyEquivalent: "")
                item.target = self
                item.tag = i
                item.state = canvas.ink == color.1 ? .on : .off
                item.image = swatch(color.1)
            }
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY), in: button)
        default:
            if (lastTool == .marker) != (action == .marker) { swap(&canvas.ink, &otherInk) }
            lastTool = action
            canvas.tool = action
            if !wasEditing, let screen = window?.screen ?? NSScreen.main { resize(screen: screen, fit: false) }
        }
        refreshTools()
    }

    private func swatch(_ color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [color]))
    }

    @objc private func selectInk(_ sender: NSMenuItem) {
        canvas.ink = Self.colors[sender.tag].1
        refreshTools()
    }

    private func refreshTools() {
        tools.isHidden = !editing
        for choice in choices {
            choice.isHidden = !editing
            choice.selected = choice.color.map { $0 == canvas.ink } ?? (choice.weight == canvas.weight)
        }
        for case let button as CaptureButton in tools.subviews + bar.subviews {
            button.chosen = button.command == canvas.tool || (button.command == .annotate && editing)
            if button.command == .undo { button.isEnabled = canvas.canUndo }
            if button.command == .redo { button.isEnabled = canvas.canRedo }
        }
        if let tool = canvas.tool {
            let help = switch tool {
            case .write: "单击图片输入文字，回车确认，Esc 取消输入"
            case .number: "单击图片添加连续序号"
            case .tick, .cross: "单击图片添加" + tool.rawValue
            default: "在图片上拖动绘制" + tool.rawValue
            }
            caption.stringValue = help
            viewport.toolTip = nil
        } else {
            caption.stringValue = "截图预览   \(image.width) × \(image.height)   ·   \(Int((scale * 100).rounded()))%"
            viewport.toolTip = "拖动图片移动窗口 · 双指捏合或按住 ⌥ 滚动缩放"
        }
    }

    func zoom(_ factor: CGFloat) {
        canvas.endText()
        guard let screen = window?.screen ?? NSScreen.main else { return }
        if factor > 0 {
            let minScale = min(0.10, 120 / max(1, natural.width))
            scale = min(8, max(minScale, scale * factor))
        }
        if let previous = anchoredImage {
            if factor == 0 { scale = min(1, screen.visibleFrame.width / natural.width, screen.visibleFrame.height / natural.height) }
            let size = CGSize(width: max(1, (natural.width * scale).rounded()), height: max(1, (natural.height * scale).rounded()))
            anchoredImage = CGRect(x: previous.midX - size.width / 2, y: previous.midY - size.height / 2,
                                   width: size.width, height: size.height)
        }
        resize(screen: screen, fit: factor == 0)
    }

    override func draw(_ dirtyRect: NSRect) {
        if anchor == nil { super.draw(dirtyRect) }
    }

    private func layoutDock(_ available: CGFloat) {
        let gap: CGFloat = 3
        let toolSize = editing ? tools.arrangeTools(available: available) : .zero
        let toolHeight = toolSize.height
        let swatches: CGFloat = editing ? CGFloat(choices.count * 24 + 22) : 0
        let split = swatches + bar.frame.width > available
        let lowerHeight: CGFloat = split ? 76 : 42
        let w = max(toolSize.width,
                    split ? max(swatches, bar.frame.width) : swatches + bar.frame.width)
        dock.frame.size = CGSize(width: w, height: lowerHeight + toolHeight)
        dock.styleRowY = split ? 40 : 6
        dock.dividerX = CGFloat(9 + Self.colors.count * 24 + 5)
        dock.needsDisplay = true
        tools.frame = CGRect(x: 0, y: lowerHeight - gap, width: w, height: toolHeight + gap)
        bar.frame.origin = CGPoint(x: split ? (w - bar.frame.width) / 2 : w - bar.frame.width, y: 0)
        for (i, choice) in choices.enumerated() {
            choice.frame.origin = CGPoint(x: CGFloat(9 + i * 24 + (i >= Self.colors.count ? 10 : 0)), y: dock.styleRowY)
        }
    }

    private func resize(screen: NSScreen, fit: Bool) {
        defer { textSelection?.positionBar() }
        layoutDock(screen.visibleFrame.width - 24)
        if let imageFrame = anchoredImage {
            let safe = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            let size = dock.frame.size
            // A zoomed pin can be much larger than the display. Keep the
            // window bounded and scroll the original canvas to its visible part.
            let clipped = imageFrame.intersection(screen.frame)
            let visible = clipped.isEmpty ? imageFrame.captureClamped(to: screen.frame).intersection(screen.frame) : clipped
            var y = visible.minY - size.height - 7
            if y < safe.minY {
                y = visible.maxY + 7 + size.height <= safe.maxY ? visible.maxY + 7 : safe.minY
            }
            let barFrame = CGRect(x: visible.midX - size.width / 2, y: y, width: size.width, height: size.height)
                .captureClamped(to: safe).integral
            let host = visible.union(barFrame).integral
            anchor = host
            if let window { window.setFrame(host, display: true) }
            else { frame.size = host.size }
            caption.isHidden = true
            dock.frame = barFrame.offsetBy(dx: -host.minX, dy: -host.minY)
            viewport.frame = visible.offsetBy(dx: -host.minX, dy: -host.minY)
            canvas.frame.size = imageFrame.size
            viewport.hasHorizontalScroller = false
            viewport.hasVerticalScroller = false
            canvas.scroll(CGPoint(x: visible.minX - imageFrame.minX, y: imageFrame.maxY - visible.maxY))
            scale = imageFrame.width / natural.width
            refreshTools()
            return
        }
        let safe = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let maxWidth = min(safe.width, 1080)
        let extra = dock.frame.height - 42
        let chrome = 77 + extra
        if fit {
            // Fit the width of a long page, leaving its text readable.
            scale = min(1, (maxWidth - 16) / natural.width)
            if natural.height < natural.width * 1.8 {
                scale = min(scale, max(1, safe.height - chrome - 13) / natural.height)
            }
        }
        let size = CGSize(width: max(1, (natural.width * scale).rounded()),
                          height: max(1, (natural.height * scale).rounded()))
        let w = max(dock.frame.width, min(size.width + 16, maxWidth))
        let h = min(safe.height, max(48, size.height) + chrome)
        if let window {
            let rect = CGRect(x: window.frame.midX - w / 2, y: window.frame.midY - h / 2, width: w, height: h)
            window.setFrame(rect.captureClamped(to: safe).integral, display: true)
        } else {
            frame.size = CGSize(width: w, height: h)
        }
        dock.frame.origin = CGPoint(x: floor((w - dock.frame.width) / 2), y: 0)
        caption.frame = CGRect(x: 6, y: h - 24, width: w - 12, height: 18)
        refreshTools()
        let vw = min(w - 16, size.width), vh = min(h - chrome, size.height)
        viewport.frame = CGRect(x: floor((w - vw) / 2), y: 47 + extra + floor((h - chrome - vh) / 2), width: vw, height: vh)
        canvas.frame.size = size
        if fit { canvas.scroll(.zero) }
        viewport.reflectScrolledClipView(viewport.contentView)
    }
}

final class CaptureScrollHUD: CapturePlate {
    private let preview = NSImageView(frame: .zero)
    private let status = CapturePlate.label("正在准备长截图…")
    private let dimensions = CapturePlate.label("", size: 11)
    private let undo: CaptureButton
    var canUndo: Bool { undo.isEnabled }
    private let finish: CaptureButton
    private let pause: CaptureButton
    private let resume: CaptureButton
    var pauseAction: CaptureAction? {
        if !pause.isHidden && pause.isEnabled { return .pause }
        if !resume.isHidden && resume.isEnabled { return .resume }
        return nil
    }

    init(action: @escaping (CaptureAction) -> Void) {
        undo = CaptureButton(.undo, compact: true, invoke: action)
        finish = CaptureButton(.finish, compact: false, invoke: action)
        pause = CaptureButton(.pause, compact: true, invoke: action)
        resume = CaptureButton(.resume, compact: true, invoke: action)
        let close = CaptureButton(.close, compact: true, invoke: action)
        super.init(frame: CGRect(x: 0, y: 0, width: 222, height: 264))
        status.frame = CGRect(x: 5, y: 233, width: 212, height: 20)
        dimensions.frame = CGRect(x: 5, y: 47, width: 212, height: 16)
        dimensions.textColor = Self.blue
        preview.frame = CGRect(x: 12, y: 69, width: 198, height: 156)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.isEditable = false
        for view in [preview, status, dimensions, undo, finish, pause, resume, close] as [NSView] { addSubview(view) }
        close.frame.origin = CGPoint(x: 12, y: 9)
        undo.frame.origin = CGPoint(x: 54, y: 9)
        pause.frame.origin = CGPoint(x: 96, y: 9)
        resume.frame.origin = pause.frame.origin
        finish.frame.origin = CGPoint(x: 148, y: 9)
        undo.isEnabled = false
        finish.isEnabled = false
        pause.isEnabled = false
        resume.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { true }

    func update(_ update: CaptureStitch.Update, width: Int) {
        if let thumbnail = update.thumbnail { preview.image = NSImage(cgImage: thumbnail, size: .zero) }
        dimensions.stringValue = "\(width) × \(update.height) px"
        undo.isEnabled = update.canUndo
        finish.isEnabled = true
        pause.isEnabled = true
        status.stringValue = update.rows == -1 ? "未对齐，请向上回滚再慢慢向下" : "在选区内缓慢向下滚动"
    }

    func setPaused(_ paused: Bool, message: String, allowResume: Bool = true) {
        pause.isHidden = paused
        resume.isHidden = !paused || !allowResume
        status.stringValue = message
    }
}

final class CaptureGuide: NSView {
    let region: CGRect

    init(region: CGRect, frame: CGRect) {
        self.region = region
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: bounds)
        shade.windingRule = .evenOdd
        shade.appendRect(region)
        NSColor.black.withAlphaComponent(0.22).setFill()
        shade.fill()
        CapturePlate.accent.setStroke()
        let border = NSBezierPath(rect: region)
        border.lineWidth = 2
        border.stroke()
    }
}
