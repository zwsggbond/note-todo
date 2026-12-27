import AppKit

extension CaptureUIChecks {
    /// Measure main-thread handling and submission, not display refresh latency.
    /// All operations use a generated page. Optional live capture is timed only.
    static func measure(_ stub: CaptureStub, screen: NSScreen, live: Bool) async throws {
        func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
        func report(_ label: String, _ samples: [Double]) {
            let t = samples.sorted()
            print(String(format: "%@ n=%d median=%.3f p95=%.3f ms", label, t.count, t[t.count / 2],
                         t[Int(ceil(Double(t.count) * 0.95)) - 1]))
        }
        if live && CGPreflightScreenCaptureAccess() {
            var samples = [Double]()
            for _ in 0..<5 {
                let source = CaptureScreenSource(screen: screen)
                let start = now()
                _ = try await source.desktop()
                samples.append(now() - start)
            }
            report("Desktop snapshot", samples)
        }
        let session = CaptureSession { _ in stub }
        var drags = [Double](), pins = [Double](), moves = [Double](), zooms = [Double]()
        print("Generated display", stub.image.width, stub.image.height)
        for _ in 0..<4 {
            session.start(.pin)
            try await wait("benchmark selector") { view(CaptureOverlay.self) != nil }
            let overlay = view(CaptureOverlay.self)!
            let window = overlay.window!
            let w = overlay.bounds.width, h = overlay.bounds.height
            func event(_ type: NSEvent.EventType, x: CGFloat, y: CGFloat) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [],
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            func flush(_ panel: NSWindow) { panel.displayIfNeeded(); CATransaction.flush() }
            overlay.mouseDown(with: event(.leftMouseDown, x: floor(w * 0.12), y: floor(h * 0.15)))
            flush(window)
            for i in 0..<24 {
                let drag = event(.leftMouseDragged, x: floor(w * (0.4 + CGFloat(i) * 0.02)), y: floor(h * 0.82))
                let t = now()
                overlay.mouseDragged(with: drag)
                flush(window)
                drags.append(now() - t)
            }
            let t = now()
            overlay.mouseUp(with: event(.leftMouseUp, x: floor(w * 0.86), y: floor(h * 0.82)))
            guard let pin = NSApp.windows.compactMap({ $0 as? CapturePanel }).first(where: { $0.isVisible && $0 !== window }) else {
                throw CaptureError.empty
            }
            flush(pin)
            pins.append(now() - t)
            let origin = pin.frame.origin
            for i in 0..<16 {
                let start = now()
                pin.setFrameOrigin(NSPoint(x: origin.x + CGFloat(i), y: origin.y))
                flush(pin)
                moves.append(now() - start)
            }
            for i in 0..<6 {
                let start = now()
                pin.handleKey?(i.isMultiple(of: 2) ? .zoomOut : .zoomIn)
                flush(pin)
                zooms.append(now() - start)
            }
            pin.handleKey?(.close)
        }
        report("Drag selection", drags)
        report("Release to pin", pins)
        report("Move window", moves)
        report("Zoom pin", zooms)
    }
}
