import AppKit

enum CaptureAction: String {
    case annotate = "标注", apply = "应用"
    case write = "文字", arrow = "箭头", rectangle = "矩形", ellipse = "椭圆", number = "序号", ink = "颜色"
    case tick = "对勾", cross = "叉号"
    case line = "直线", pencil = "画笔", marker = "荧光笔", mosaic = "马赛克", eraser = "橡皮擦"
    case weight = "粗细", redo = "重做"
    case screen = "全屏", window = "选窗口", area = "框选"
    case scroll = "长截图", selectText = "原图选字", text = "提取文字", pin = "贴图", save = "保存", copy = "复制", close = "关闭"
    case undo = "撤回", finish = "完成", resume = "继续", pause = "暂停"
    case zoomIn = "放大", zoomOut = "缩小", fit = "适应窗口"

    var symbol: String {
        switch self {
        case .annotate: "pencil.tip.crop.circle"
        case .apply: "checkmark"
        case .write: "textformat"
        case .pencil: "pencil"
        case .marker: "highlighter"
        case .mosaic: "square.grid.3x3.fill"
        case .eraser: "eraser"
        case .line: "line.diagonal"
        case .weight: "lineweight"
        case .redo: "arrow.uturn.forward"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "oval"
        case .number: "1.circle"
        case .tick: "checkmark.circle"
        case .cross: "xmark.circle"
        case .ink: "paintpalette"
        case .screen: "display"
        case .window: "macwindow"
        case .area: "viewfinder"
        case .scroll: "arrow.down.to.line"
        case .selectText: "character.cursor.ibeam"
        case .text: "text.viewfinder"
        case .pin: "pin"
        case .save: "square.and.arrow.down"
        case .copy: "doc.on.doc"
        case .close: "xmark"
        case .undo: "arrow.uturn.backward"
        case .finish: "checkmark"
        case .resume: "play.fill"
        case .pause: "pause.fill"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        case .fit: "arrow.down.right.and.arrow.up.left"
        }
    }

    @MainActor var tip: String {
        let keys = CaptureKey.allCases.filter { $0.action == self || (self == .resume && $0 == .pauseResume) }
        let labels = CaptureKeyMap.shared.labels(keys)
        return labels.isEmpty ? rawValue : rawValue + "  " + labels
    }
}

extension CaptureKey {
    var action: CaptureAction {
        switch self {
        case .area: .area
        case .window, .switchMode: .window
        case .screen, .selectAll: .screen
        case .text: .text
        case .pin: .pin
        case .save: .save
        case .scroll: .scroll
        case .copy, .confirmCopy: .copy
        case .close, .closeWindow: .close
        case .pauseResume: .pause
        case .undo: .undo
        case .annotate: .annotate
        case .redo: .redo
        case .pencil: .pencil
        case .marker: .marker
        case .mosaic: .mosaic
        case .finish: .finish
        case .zoomIn, .plus: .zoomIn
        case .zoomOut: .zoomOut
        case .fit: .fit
        }
    }
}

final class CapturePanel: NSPanel {
    var handleKey: ((CaptureAction) -> Void)?
    weak var textSelection: CaptureText?
    override var canBecomeKey: Bool { !ignoresMouseEvents }

    init(frame: CGRect, view: NSView, overlay: Bool = false) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = !overlay && !(view is CapturePin) && (view as? CaptureViewer)?.anchor == nil
        animationBehavior = .none
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        level = overlay ? .screenSaver : .floating
        acceptsMouseMovedEvents = true
        contentView = view
        setFrame(frame, display: false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private func dispatchKey(_ event: NSEvent) -> Bool {
        if let textSelection, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "a" {
            textSelection.selectAll(nil)
            return true
        }
        if let viewer = contentView as? CaptureViewer, viewer.canvas.typing { return false }
        guard let shortcut = ClipboardShortcut(event: event, enabled: true) else { return false }
        return dispatch(shortcut, repeated: event.isARepeat)
    }

    // A registered Carbon hot key consumes the normal keyDown. Give a
    // focused screenshot window the same single-key actions either way.
    static func routeSingleKey(_ shortcut: ClipboardShortcut?) -> Bool {
        guard let shortcut, shortcut.modifiers == 0,
              let panel = NSApp.keyWindow as? CapturePanel else { return false }
        return panel.dispatch(shortcut, repeated: false)
    }

    private func dispatch(_ shortcut: ClipboardShortcut, repeated: Bool) -> Bool {
        guard let handleKey else { return false }
        let scope: CaptureScope
        switch contentView {
        case is CaptureOverlay: scope = .selection
        case is CaptureScrollHUD: scope = .scrolling
        case let viewer as CaptureViewer:
            if viewer.canvas.typing || viewer.canvas.drawing { return true }
            scope = .preview
        case is CapturePin: scope = .pin
        default: return false
        }
        guard let key = CaptureKeyMap.shared.match(shortcut, scope: scope) else {
            return (contentView as? CapturePin)?.nudge(shortcut) ?? false
        }
        if repeated && ![.zoomIn, .zoomOut].contains(key.action) { return true }
        if key == .switchMode, let overlay = contentView as? CaptureOverlay {
            handleKey(overlay.mode == .window ? .area : .window)
        } else if key == .pauseResume, let hud = contentView as? CaptureScrollHUD {
            if let action = hud.pauseAction { handleKey(action) }
        } else {
            handleKey(key.action)
        }
        return true
    }

    override func resignKey() {
        (contentView as? CaptureViewer)?.canvas.endText()
        super.resignKey()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isKeyWindow && dispatchKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        // Capture single keys before a scroll view or focused button can consume them.
        if event.type == .keyDown && dispatchKey(event) { return }
        super.sendEvent(event)
    }

    override func cancelOperation(_ sender: Any?) {
        // A key event has already been matched above. Don't let AppKit restore
        // an unassigned Escape via its automatic cancelOperation: binding.
        if NSApp.currentEvent?.type != .keyDown { handleKey?(.close) }
    }

    override func keyDown(with event: NSEvent) { _ = dispatchKey(event) }

}

class CapturePlate: NSView {
    static let accent = NSColor(srgbRed: 0.20, green: 0.80, blue: 1.0, alpha: 1)
    // Keep the tools legible over both light and dark screenshots.
    static let surface = NSColor(srgbRed: 0.985, green: 0.99, blue: 1, alpha: 1)
    static let ink = NSColor(srgbRed: 0.16, green: 0.21, blue: 0.29, alpha: 1)
    static let secondary = NSColor(srgbRed: 0.33, green: 0.39, blue: 0.47, alpha: 1)
    static let blue = NSColor(srgbRed: 0.105, green: 0.37, blue: 0.81, alpha: 1)
    static let selected = NSColor(srgbRed: 0.87, green: 0.92, blue: 1, alpha: 1)
    static let separator = NSColor(srgbRed: 0.84, green: 0.87, blue: 0.91, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
        Self.surface.setFill()
        shape.fill()
        Self.ink.withAlphaComponent(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.65 : 0.22).setStroke()
        shape.stroke()
    }

    static func label(_ text: String, size: CGFloat = 12) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.textColor = ink
        label.font = .systemFont(ofSize: size, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        return label
    }
}

final class CaptureButton: NSButton {
    let command: CaptureAction
    private let invoke: (CaptureAction) -> Void
    var chosen = false { didSet { needsDisplay = true; setAccessibilityValue(chosen) } }
    private var hovered = false
    let primary: Bool
    private var tracking: NSTrackingArea?

    init(_ command: CaptureAction, compact: Bool, primary: Bool? = nil, invoke: @escaping (CaptureAction) -> Void) {
        self.command = command
        self.invoke = invoke
        self.primary = primary ?? [.copy, .finish, .apply].contains(command)
        super.init(frame: .zero)
        let symbol = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
        title = compact && symbol != nil ? "" : command.rawValue
        image = symbol?.withSymbolConfiguration(.init(pointSize: title.isEmpty ? 15 : 14, weight: .medium))
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        isBordered = false
        font = .systemFont(ofSize: 13, weight: .medium)
        appearance = NSAppearance(named: .aqua)
        updateTip()
        NotificationCenter.default.addObserver(self, selector: #selector(updateTip),
                                               name: CaptureKeyMap.changed, object: nil)
        setAccessibilityLabel(command.rawValue)
        target = self
        action = #selector(performAction)
        let width = title.isEmpty ? 32 : 40 + 13 * title.count
        frame.size = NSSize(width: width, height: 30)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    @objc private func updateTip() { toolTip = command.tip }
    @objc private func performAction() { invoke(command) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let emphasized = primary && isEnabled
        let tint: NSColor = if !isEnabled { CapturePlate.ink.withAlphaComponent(0.52) }
            else if emphasized { .white }
            else if command == .close && hovered { .systemRed }
            else if chosen || hovered { CapturePlate.blue }
            else if command == .close { CapturePlate.secondary }
            else { CapturePlate.ink }
        if isEnabled && (primary || chosen || hovered || isHighlighted) {
            let fill: NSColor
            if primary {
                fill = CapturePlate.blue.blended(withFraction: isHighlighted ? 0.23 : hovered ? 0.10 : 0,
                                                   of: .black) ?? CapturePlate.blue
            } else if command == .close {
                fill = NSColor.systemRed.withAlphaComponent(0.10)
            } else {
                fill = chosen || isHighlighted ? CapturePlate.selected : CapturePlate.blue.withAlphaComponent(0.07)
            }
            fill.setFill()
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7)
            shape.fill()
            if chosen {
                CapturePlate.blue.withAlphaComponent(0.33).setStroke()
                NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7).stroke()
            }
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: tint]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        let gap: CGFloat = image == nil || title.isEmpty ? 0 : 5
        let icon = image?.withSymbolConfiguration(.init(paletteColors: [tint]))
        let width = icon?.size.width ?? 0
        let left = floor((bounds.width - width - gap - size.width) / 2)
        // Use each SF Symbol's native metrics to avoid blurring thin strokes at 1×.
        if let icon {
            let origin = CGPoint(x: left, y: floor(bounds.midY - icon.size.height / 2))
            icon.draw(in: CGRect(origin: origin, size: icon.size), from: .zero,
                      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        text.draw(at: CGPoint(x: left + width + gap, y: bounds.midY - size.height / 2), withAttributes: attrs)
    }
}

final class CaptureBar: CapturePlate {
    private let startsGroup: Set<CaptureAction>

    override func draw(_ dirtyRect: NSRect) {
        if !(superview is CapturePlate) { super.draw(dirtyRect) }
        Self.separator.setFill()
        for case let button as CaptureButton in subviews where startsGroup.contains(button.command) && button.frame.minX > 12 {
            NSRect(x: button.frame.minX - 7, y: button.frame.midY - 9, width: 1, height: 18).fill()
        }
    }

    init(_ commands: [CaptureAction], compact: Bool = false, invoke: @escaping (CaptureAction) -> Void) {
        if commands.contains(.pencil) { startsGroup = [.pencil, .write, .undo] }
        else if commands.contains(.apply) { startsGroup = [.close] }
        else if commands.contains(.copy) { startsGroup = [.pin, .close] }
        else { startsGroup = [] }
        super.init(frame: .zero)
        var x: CGFloat = 6
        for command in commands {
            let button = CaptureButton(command, compact: (compact && command != .apply) || command == .close,
                                       primary: command == .copy && commands.contains(.apply) ? false : nil, invoke: invoke)
            if startsGroup.contains(command) { x += 10 }
            button.frame.origin = CGPoint(x: x, y: 6)
            addSubview(button)
            x = button.frame.maxX + 3
        }
        frame.size = CGSize(width: x + 3, height: 42)
    }

    // Reflow only at button boundaries on narrow displays.
    func arrangeTools(available: CGFloat) -> CGSize {
        var x: CGFloat = 6, line: CGFloat = 0, width: CGFloat = 0
        for case let button as CaptureButton in subviews {
            if startsGroup.contains(button.command) { x += 10 }
            if x + button.frame.width + 6 > available { line += 34; x = 6 }
            button.frame.origin = CGPoint(x: x, y: line)
            x = button.frame.maxX + 3
            width = max(width, x + 3)
        }
        for button in subviews { button.frame.origin.y = line + 6 - button.frame.minY }
        needsDisplay = true
        return CGSize(width: width, height: line + 38)
    }

    required init?(coder: NSCoder) { fatalError() }
}

extension CGRect {
    func captureClamped(to bounds: CGRect) -> CGRect {
        CGRect(x: max(bounds.minX, min(minX, bounds.maxX - width)),
               y: max(bounds.minY, min(minY, bounds.maxY - height)), width: width, height: height)
    }
}
