import AppKit

/// Retain the frozen desktop once. Dragging only changes layer geometry and
/// the short dimensions label, never a screen-sized bitmap or clipping path.
@MainActor
final class CaptureBackdrop: NSView {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    private let dimmers = (0..<4).map { _ in CALayer() }
    private let lines = (0..<4).map { _ in CALayer() }
    private let dots = (0..<8).map { _ in CALayer() }
    private let badge = CALayer()
    private let text = CATextLayer()
    private var lastLabel: String?

    init(image: CGImage, frame: CGRect, ratio: CGFloat) {
        super.init(frame: frame)
        let root = CALayer()
        root.contents = image
        root.contentsScale = ratio
        root.contentsGravity = .resize
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        for shade in dimmers {
            shade.backgroundColor = NSColor.black.withAlphaComponent(0.44).cgColor
            root.addSublayer(shade)
        }
        for line in lines {
            line.backgroundColor = CapturePlate.accent.cgColor
            root.addSublayer(line)
        }
        for dot in dots {
            dot.backgroundColor = NSColor.white.cgColor
            dot.cornerRadius = 3.5
            root.addSublayer(dot)
        }
        badge.backgroundColor = CapturePlate.surface.cgColor
        badge.borderWidth = 1
        badge.borderColor = CapturePlate.ink.withAlphaComponent(0.18).cgColor
        badge.cornerRadius = 7
        text.contentsScale = ratio
        text.foregroundColor = CapturePlate.ink.cgColor
        text.font = Self.font
        text.fontSize = Self.font.pointSize
        text.alignmentMode = .center
        text.truncationMode = .end
        badge.addSublayer(text)
        root.addSublayer(badge)
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(_ rect: CGRect?, label: String?, showHandles: Bool, safe: CGRect, avoiding bar: CGRect?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let clipped = rect?.intersection(bounds) ?? .zero
        let active = !clipped.isEmpty
        let r = active ? clipped : .zero
        let x = r.minX, y = r.minY, w = r.width, h = r.height
        dimmers[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: y)
        dimmers[1].frame = CGRect(x: 0, y: y + h, width: bounds.width, height: bounds.height - y - h)
        dimmers[2].frame = CGRect(x: 0, y: y, width: x, height: h)
        dimmers[3].frame = CGRect(x: x + w, y: y, width: bounds.width - x - w, height: h)
        for line in lines { line.isHidden = !active }
        for dot in dots { dot.isHidden = !showHandles || !active }
        badge.isHidden = !active
        guard active, let label else { return }
        lines[0].frame = CGRect(x: x - 1, y: y - 1, width: w + 2, height: 2)
        lines[1].frame = CGRect(x: x - 1, y: y + h - 1, width: w + 2, height: 2)
        lines[2].frame = CGRect(x: x - 1, y: y, width: 2, height: h)
        lines[3].frame = CGRect(x: x + w - 1, y: y, width: 2, height: h)
        if showHandles {
            for (dot, point) in zip(dots, CaptureOverlay.handles) {
                dot.frame = CGRect(x: x + point.x * w - 3.5, y: y + point.y * h - 3.5, width: 7, height: 7)
            }
        }
        if lastLabel != label {
            lastLabel = label
            text.string = label
            let size = (label as NSString).size(withAttributes: [.font: Self.font])
            let width = min(safe.width, ceil(size.width) + 20)
            badge.bounds = CGRect(x: 0, y: 0, width: width, height: 24)
            text.frame = CGRect(x: 6, y: 4, width: width - 12, height: 16)
        }
        let top = r.maxY + 32 < safe.maxY ? r.maxY + 7 : r.maxY - 32
        var tag = CGRect(origin: CGPoint(x: x, y: top), size: badge.bounds.size).captureClamped(to: safe)
        if let bar, tag.intersects(bar) {
            tag.origin.y = max(safe.minY, r.maxY - 33)
            tag.origin.x = min(safe.maxX - tag.width, x + 9)
        }
        badge.frame = tag
    }
}
