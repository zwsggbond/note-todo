import AppKit

/// Geometry stays in the original image's top-left pixel space, independent
/// of scrolling, zoom and the scale of the display hosting the preview.
@MainActor
struct CaptureHistory {
    let image: CGImage
    let unit: CGFloat
    fileprivate var marks = [CaptureMark]()
    fileprivate var future = [CaptureMark]()
    var hasEdits: Bool { !marks.isEmpty || !future.isEmpty }
}

@MainActor
private struct CaptureMark {
    let tool: CaptureAction
    let ink: NSColor
    let start: CGPoint
    var end: CGPoint
    var text = ""
    var weight: CGFloat = 1
    var points = [CGPoint]()
    var freehand: Bool { tool == .pencil || tool == .marker || tool == .eraser }

    func draw(in area: CGRect, unit: CGFloat, source: CGImage, mosaic: (CGFloat) -> CGImage?) {
        let unit = unit * weight
        let box = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
        ink.set()
        let path: NSBezierPath
        switch tool {
        case .line, .pencil, .marker, .eraser:
            path = NSBezierPath()
            path.move(to: start)
            for p in points { path.line(to: p) }
            path.line(to: end)
            if tool == .marker { ink.withAlphaComponent(0.37).setStroke() }
            if tool == .eraser, let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.beginPath()
                ctx.move(to: start)
                for point in points { ctx.addLine(to: point) }
                ctx.addLine(to: end)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.setLineWidth(18 * unit)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                drawImage(source, in: area, context: ctx)
                ctx.restoreGState()
                return
            }
        case .mosaic:
            guard !box.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
            ctx.saveGState()
            ctx.clip(to: box.integral)
            if let tiles = mosaic(unit) {
                drawImage(tiles, in: area, context: ctx, quality: .none)
            } else {
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fill(box.integral)
            }
            ctx.restoreGState()
            return
        case .rectangle: path = NSBezierPath(rect: box)
        case .ellipse: path = NSBezierPath(ovalIn: box)
        case .arrow:
            path = NSBezierPath()
            path.move(to: start)
            path.line(to: end)
            let dx = end.x - start.x, dy = end.y - start.y
            let angle = atan2(dy, dx), length = min(13 * unit, hypot(dx, dy) * 0.45)
            for side in [angle - 0.48, angle + 0.48] {
                path.move(to: end)
                path.line(to: CGPoint(x: end.x - length * cos(side), y: end.y - length * sin(side)))
            }
        case .tick, .cross:
            let d = min(24 * unit, area.width, area.height)
            let rect = CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d).captureClamped(to: area)
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: rect.minX + d * x, y: rect.minY + d * y)
            }
            path = NSBezierPath()
            if tool == .tick {
                path.move(to: point(0.10, 0.51))
                path.line(to: point(0.39, 0.80))
                path.line(to: point(0.90, 0.18))
            } else {
                path.move(to: point(0.18, 0.18))
                path.line(to: point(0.82, 0.82))
                path.move(to: point(0.18, 0.82))
                path.line(to: point(0.82, 0.18))
            }
        case .number, .write:
            let badge = tool == .number
            let font = NSFont.systemFont(ofSize: (badge ? 14 : 17) * unit, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: badge ? NSColor.white : ink]
            let label = text as NSString
            if badge {
                let size = label.size(withAttributes: attrs)
                let d = max(24 * unit, size.width + 8 * unit)
                let rect = CGRect(x: start.x - d / 2, y: start.y - d / 2, width: d, height: d).captureClamped(to: area)
                NSBezierPath(ovalIn: rect).fill()
                label.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            } else {
                let pad = 4 * unit
                let limit = CGSize(width: max(1, area.width - 2 * pad), height: .greatestFiniteMagnitude)
                let measured = label.boundingRect(with: limit, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
                let rect = CGRect(origin: start, size: CGSize(width: min(area.width, ceil(measured.width) + 2 * pad),
                                    height: ceil(measured.height) + 2 * pad)).captureClamped(to: area)
                label.draw(with: rect.insetBy(dx: pad, dy: pad), options: [.usesLineFragmentOrigin, .usesFontLeading],
                           attributes: attrs)
            }
            return
        default: return
        }
        path.lineWidth = (tool == .marker ? 15 : 2.5) * unit
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}

private func drawImage(_ image: CGImage, in area: CGRect, context: CGContext, quality: CGInterpolationQuality = .high) {
    context.translateBy(x: 0, y: area.height)
    context.scaleBy(x: 1, y: -1)
    context.interpolationQuality = quality
    context.draw(image, in: area)
}

final class CaptureCanvas: NSView, NSTextFieldDelegate {
    private(set) var history: CaptureHistory
    var image: CGImage { history.image }
    private let area: CGRect
    var weight: CGFloat = 1
    private var tiles: [CGFloat: CGImage] = [:]
    var tool: CaptureAction? {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var ink: NSColor
    var edited: (() -> Void)?
    var finishTool: (() -> Void)?
    var showBoundary = false
    private var pending: CaptureMark?
    private var editor: NSTextField?
    private var pausedKeys = false
    var typing: Bool { editor != nil }
    var drawing: Bool { pending != nil && !typing }
    var canUndo: Bool { !history.marks.isEmpty }
    var canRedo: Bool { !history.future.isEmpty }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(_ image: CGImage, ratio: CGFloat, ink: NSColor, history: CaptureHistory? = nil) {
        self.ink = ink
        area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        self.history = history ?? CaptureHistory(image: image, unit: min(ratio, max(0.5, min(area.width, area.height) / 32)))
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == nil ? .openHand : (tool == .write ? .iBeam : .crosshair))
    }

    private func pixel(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(1, max(0, p.x / bounds.width)) * area.width,
                       y: min(1, max(0, p.y / bounds.height)) * area.height)
    }

    override func mouseDown(with event: NSEvent) {
        guard let tool else { window?.performDrag(with: event); return }
        if typing { endText(); return }
        let start = pixel(event)
        pending = CaptureMark(tool: tool, ink: ink, start: start, end: start, weight: weight)
        if tool == .write {
            guard let host = window?.contentView else { pending = nil; return }
            let point = host.convert(event.locationInWindow, from: nil)
            let field = NSTextField(string: "")
            field.frame = CGRect(x: point.x, y: point.y - 28, width: min(260, max(1, host.bounds.width - 24)), height: 28)
                .captureClamped(to: host.bounds.insetBy(dx: min(12, host.bounds.width / 8), dy: min(6, host.bounds.height / 8)))
            field.placeholderString = "输入文字，回车确认"
            field.font = .systemFont(ofSize: 16, weight: .medium)
            field.appearance = NSAppearance(named: .aqua)
            field.textColor = ink
            field.delegate = self
            field.setAccessibilityLabel("标注文字")
            host.addSubview(field)
            editor = field
            // Carbon also intercepts unmodified letters before the input method.
            pausedKeys = ClipboardHotKey.pauseForRecording()
            if window?.makeFirstResponder(field) != true { endText(cancel: true) }
        } else if tool == .tick || tool == .cross {
            commit()
        } else if tool == .number {
            pending?.text = String(1 + history.marks.filter { $0.tool == .number }.count)
            commit()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if typing { endText() }
        else if drawing { pending = nil; needsDisplay = true }
        else { finishTool?() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !typing, pending != nil else { return }
        let p = pixel(event)
        if pending?.freehand == true, pending?.end != p { pending?.points.append(p) }
        pending?.end = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !typing, var mark = pending else { return }
        mark.end = pixel(event)
        let dx = abs(mark.end.x - mark.start.x), dy = abs(mark.end.y - mark.start.y)
        let length = mark.freehand || mark.tool == .arrow || mark.tool == .line ? hypot(dx, dy) : min(dx, dy)
        pending = length >= 1 || !mark.points.isEmpty ? mark : nil
        commit()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.cancelOperation(_:)) { endText(cancel: true); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { endText(); return true }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) { endText() }

    func endText(cancel: Bool = false) {
        guard let field = editor else { return }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        editor = nil
        field.delegate = nil
        field.abortEditing()
        field.removeFromSuperview()
        if pausedKeys { ClipboardHotKey.resumeAfterRecording(); pausedKeys = false }
        if cancel || value.isEmpty { pending = nil }
        else { pending?.text = value }
        commit()
    }

    private func commit() {
        if let pending {
            history.marks.append(pending)
            history.future.removeAll()
        }
        pending = nil
        needsDisplay = true
        edited?()
    }

    func undoMark() {
        endText()
        if let mark = history.marks.popLast() { history.future.append(mark) }
        needsDisplay = true
        edited?()
    }

    func redoMark() {
        endText()
        if let mark = history.future.popLast() { history.marks.append(mark) }
        needsDisplay = true
        edited?()
    }

    // Keep only a small downsampled image per block size, never a bitmap per stroke.
    private func mosaic(_ unit: CGFloat) -> CGImage? {
        if let cached = tiles[unit] { return cached }
        let block = max(6, 12 * unit)
        let w = max(1, Int(area.width / block)), h = max(1, Int(area.height / block))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        tiles[unit] = ctx.makeImage()
        return tiles[unit]
    }

    private func drawMarks() {
        for mark in history.marks { mark.draw(in: area, unit: history.unit, source: image, mosaic: mosaic) }
        if drawing { pending?.draw(in: area, unit: history.unit, source: image, mosaic: mosaic) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // A long capture can be many screens tall. Redraw only the dirty
        // pixels behind the selection, with a small margin for interpolation.
        let sx = bounds.width / area.width, sy = bounds.height / area.height
        guard sx > 0, sy > 0 else { return }
        let pixels = dirtyRect.applying(CGAffineTransform(scaleX: 1 / sx, y: 1 / sy))
            .insetBy(dx: -2, dy: -2).integral.intersection(area)
        guard !pixels.isEmpty, let tile = pixels == area ? image : image.cropping(to: pixels) else { return }
        ctx.saveGState()
        ctx.translateBy(x: pixels.minX * sx, y: pixels.maxY * sy)
        ctx.scaleBy(x: sx, y: -sy)
        ctx.interpolationQuality = .high
        ctx.draw(tile, in: CGRect(origin: .zero, size: pixels.size))
        ctx.restoreGState()
        ctx.saveGState()
        ctx.scaleBy(x: sx, y: sy)
        drawMarks()
        ctx.restoreGState()
        if showBoundary {
            ctx.setStrokeColor(CapturePlate.accent.cgColor)
            ctx.stroke(bounds.insetBy(dx: 0.75, dy: 0.75), width: 1.5)
        }
    }

    func output() -> CGImage? {
        endText()
        guard canUndo else { return image }
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)
        else { return nil }
        ctx.draw(image, in: area)
        ctx.translateBy(x: 0, y: area.height)
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        drawMarks()
        return ctx.makeImage()
    }
}
