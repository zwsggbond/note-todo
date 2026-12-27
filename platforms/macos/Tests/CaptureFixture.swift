import AppKit
import CoreVideo

/// Runs in a different process. Only synthetic opaque content is shown. The
/// parent sends offsets over a pipe instead of sending input to other apps.
@MainActor
final class CaptureFixture {
    private let window: NSWindow
    private let scroll = NSScrollView()
    private let page = FixturePage(frame: CGRect(x: 0, y: 0, width: 352, height: 1200))

    init() {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main!
        let frame = CGRect(x: floor(screen.visibleFrame.midX) - 176, y: floor(screen.visibleFrame.midY) - 132,
                           width: 352, height: 264)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.title = "note-todo synthetic capture fixture"
        window.hasShadow = false
        window.isOpaque = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        scroll.frame = CGRect(origin: .zero, size: frame.size)
        scroll.documentView = page
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        window.contentView = scroll
        move(0)
    }

    private func move(_ y: Int) {
        if y == 0 { window.orderFrontRegardless() }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.display()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func run() {
        FileHandle.standardOutput.write(Data("\(window.windowNumber)\n".utf8))
        DispatchQueue.global().async {
            while let line = readLine(), let y = Int(line) {
                DispatchQueue.main.async { self.move(y) }
            }
            DispatchQueue.main.async { exit(0) }
        }
        NSApp.run()
    }
}

private final class FixturePage: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setShouldAntialias(false)
        let grayscale = CommandLine.arguments.contains("--grayscale")
        let scale = grayscale ? 1 : Int(window?.backingScaleFactor ?? 1)
        let width = grayscale ? 32 : 16
        for y in (Int(dirtyRect.minY) * scale)..<(Int(ceil(dirtyRect.maxY)) * scale) {
            for x in 0..<(352 / width) {
                // The two coprime periods keep an upward move from being
                // indistinguishable from scrolling to a later repeated tile.
                let byte = ((y * 53 + x * 31 + y * x) % 251) ^ ((y * 13 + x * 73) % 239)
                let v: CGFloat = grayscale ? CGFloat(byte) / 255 : ((byte & 32) == 0 ? 0 : 1)
                context.setFillColor(red: v, green: v, blue: v, alpha: 1)
                context.fill(CGRect(x: CGFloat(x * width), y: CGFloat(y) / CGFloat(scale),
                                    width: CGFloat(width), height: 1 / CGFloat(scale)))
            }
        }
    }
}

@MainActor
final class CaptureStub: CaptureSource {
    static let card = CGRect(x: 84, y: 190, width: 420, height: 212)
    let image: CGImage
    var target: CaptureTarget?
    var live: CaptureScreenSource?
    var region: CaptureRegion?
    var liveFailure: Error?
    var scrollControls: Set<CGWindowID> = []
    var scrollingPage: CGImage?
    var fixedSidebar = false

    // Draw the same menu in viewport coordinates on each tile and once on
    // the expected full-height document, including a bottom-aligned control.
    static func withSidebar(_ page: CGImage) throws -> CGImage {
        let w = page.width, h = page.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)
        else { throw CaptureError.empty }
        ctx.draw(page, in: CGRect(x: 0, y: 0, width: w, height: h))
        let panel = w / 5
        ctx.setFillColor(gray: 0.94, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: panel, height: h))
        ctx.setFillColor(gray: 0.2, alpha: 1)
        let scale = max(1, w / Int(card.width))
        for y in [h - 30 * scale, h - 64 * scale, h - 98 * scale, 8 * scale] {
            ctx.fill(CGRect(x: 10, y: y, width: panel - 20, height: 9))
        }
        guard let image = ctx.makeImage() else { throw CaptureError.empty }
        return image
    }

    init(screen: NSScreen) {
        let w = Int(screen.frame.width * screen.backingScaleFactor)
        let h = Int(screen.frame.height * screen.backingScaleFactor)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)!
        ctx.setFillColor(red: 0.25, green: 0.41, blue: 0.57, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: screen.backingScaleFactor, y: screen.backingScaleFactor)
        let rect = Self.card
        ctx.translateBy(x: rect.minX, y: rect.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let ink = NSColor(srgbRed: 0.10, green: 0.17, blue: 0.29, alpha: 1)
        let blue = NSColor(srgbRed: 0.06, green: 0.36, blue: 0.76, alpha: 1)
        NSColor.white.setFill()
        NSBezierPath(rect: CGRect(origin: .zero, size: rect.size)).fill()
        func label(_ title: String, x: CGFloat, y: CGFloat, size: CGFloat, color: NSColor) {
            (title as NSString).draw(at: CGPoint(x: x, y: y),
                withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: color])
        }
        label("项目周会", x: 24, y: 158, size: 23, color: ink)
        label("周五   15:00–15:45", x: 258, y: 162, size: 14, color: blue)
        for (i, item) in ["回顾本周进展，确认待解决的问题", "演示新功能，收集试用反馈", "确定下周的分工和交付时间"].enumerated() {
            let y = CGFloat(110 - i * 40)
            blue.withAlphaComponent(0.11).setFill()
            NSBezierPath(roundedRect: CGRect(x: 24, y: y - 3, width: 30, height: 26), xRadius: 7, yRadius: 7).fill()
            label("0" + String(i + 1), x: 31, y: y + 2, size: 12, color: blue)
            label(item, x: 67, y: y, size: 15, color: ink)
        }
        NSGraphicsContext.restoreGraphicsState()
        image = ctx.makeImage()!
    }

    func desktop() async throws -> (CGImage, [CaptureTarget]) {
        // Never put an actual desktop capture into the test overlay.
        (image, target.map { [$0] } ?? [])
    }

    func window(_ id: CGWindowID) async throws -> CGImage {
        guard id == target?.id, let live else { throw CaptureError.noWindow }
        return try await live.window(id)
    }

    func scroll(_ region: CaptureRegion, excluding controls: Set<CGWindowID>,
                receive: (CaptureFrame) async throws -> Void) async throws {
        self.region = region
        scrollControls = controls
        // Two overlapping viewports of our generated text card. Feed actual
        // padded CVPixelBuffers through the same path as ScreenCaptureKit.
        if let page = scrollingPage {
            let w = Int(region.pixels.width), h = Int(region.pixels.height)
            guard w == page.width, h < page.height else { throw CaptureError.size }
            for y in [0, page.height - h] {
                guard let crop = page.cropping(to: CGRect(x: 0, y: y, width: w, height: h)) else {
                    throw CaptureError.empty
                }
                let tile = fixedSidebar ? try Self.withSidebar(crop) : crop
                var target: CVPixelBuffer?
                guard CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &target) == kCVReturnSuccess,
                      let target, CVPixelBufferLockBaseAddress(target, []) == kCVReturnSuccess else {
                    throw CaptureError.empty
                }
                do {
                    defer { CVPixelBufferUnlockBaseAddress(target, []) }
                    guard let bytes = CVPixelBufferGetBaseAddress(target),
                          let ctx = CGContext(data: bytes, width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: CVPixelBufferGetBytesPerRow(target),
                                              space: CaptureFrame.colorSpace, bitmapInfo: CaptureFrame.format)
                    else { throw CaptureError.empty }
                    ctx.draw(tile, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                guard let frame = CaptureFrame(target) else { throw CaptureError.empty }
                try await receive(frame)
            }
            return
        }
        guard let live else { throw CaptureError.empty }
        do {
            try await live.scroll(region, excluding: controls, receive: receive)
        } catch {
            if !Task.isCancelled { liveFailure = error }
            throw error
        }
    }
}
