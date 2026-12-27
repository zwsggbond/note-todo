import AppKit
import CoreMedia
@preconcurrency import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case denied, changed, empty, size, timeout, noWindow, exclusion

    var errorDescription: String? {
        switch self {
        case .denied: "macOS 尚未允许当前应用读取屏幕。"
        case .changed: "屏幕或选区尺寸已变化，请重新截图。"
        case .empty: "无法读取画面，请确认目标内容允许截取。"
        case .size: "选区过大或过小，请调整后重试。长截图的首帧不能超过 1600 万像素。"
        case .timeout: "等待屏幕画面超时，请重试。"
        case .noWindow: "该窗口已关闭或无法截取，请重新选择。"
        case .exclusion: "无法排除截图工具窗口，请重新截图。"
        }
    }
}

struct CaptureTarget {
    let id: CGWindowID
    let name: String
    let rect: CGRect
}

/// The overlay is in unflipped, display-local points. ScreenCaptureKit uses
/// top-left points for sourceRect, and CGImage cropping uses top-left pixels.
struct CaptureRegion: Equatable {
    let pixels: CGRect
    let sourceRect: CGRect

    // Use the same rounded pixel edges as the image crop, including on
    // Retina screens and displays with a negative desktop origin.
    @MainActor func screenRect(on screen: NSScreen) -> CGRect {
        CGRect(x: screen.frame.minX + sourceRect.minX, y: screen.frame.maxY - sourceRect.maxY,
               width: sourceRect.width, height: sourceRect.height)
    }

    init(_ selection: CGRect, in bounds: CGRect, image: CGImage) {
        let rect = selection.standardized.intersection(bounds)
        let sx = CGFloat(image.width) / bounds.width, sy = CGFloat(image.height) / bounds.height
        let left = ((rect.minX - bounds.minX) * sx).rounded()
        let top = ((bounds.maxY - rect.maxY) * sy).rounded()
        let right = ((rect.maxX - bounds.minX) * sx).rounded()
        let bottom = ((bounds.maxY - rect.minY) * sy).rounded()
        pixels = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        sourceRect = CGRect(x: left / sx, y: top / sy, width: pixels.width / sx, height: pixels.height / sy)
    }
}

@MainActor
protocol CaptureSource {
    func desktop() async throws -> (CGImage, [CaptureTarget])
    func window(_ id: CGWindowID) async throws -> CGImage
    func scroll(_ region: CaptureRegion, excluding controls: Set<CGWindowID>,
                receive: (CaptureFrame) async throws -> Void) async throws
}

@MainActor
final class ScreenCapturePermission {
    static let shared = ScreenCapturePermission()
    private let preflight: () -> Bool
    private let request: () -> Bool
    private var requested = false

    init(preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
         request: @escaping () -> Bool = CGRequestScreenCaptureAccess) {
        self.preflight = preflight
        self.request = request
    }

    // Never cache a grant or denial. Only an explicit click in the permission
    // dialog may request access, and never from the read-only diagnostic.
    var granted: Bool { preflight() }

    func requestIfNeeded() -> Bool {
        if granted { return true }
        guard !requested else { return false }
        requested = true
        return request() || granted
    }

    static func guidance(for version: OperatingSystemVersion, app: URL) -> String {
        let location = version.majorVersion >= 27 ? "隐私与安全 → 录屏与系统录音" :
            (version.majorVersion >= 14 ? "隐私与安全性 → 屏幕与系统音频录制" : "隐私与安全性 → 屏幕录制")
        return """
        在“系统设置 → \(location)”里允许 note-todo 录屏。截图不采集音频，直接粘贴的权限不能用于截图。

        如果开关已经打开，请先退出并重新打开应用。仍无效时，仅移除 note-todo 的旧条目，再添加当前应用。
        \(app.path)
        """
    }
}

@MainActor
final class CaptureScreenSource: CaptureSource {
    private let screen: NSScreen

    private let permission: ScreenCapturePermission

    init(screen: NSScreen, permission: ScreenCapturePermission = .shared) {
        self.screen = screen
        self.permission = permission
    }

    private func content() async throws -> SCShareableContent {
        try Task.checkCancellation()
        let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        return list
    }

    private func display(_ list: SCShareableContent) throws -> SCDisplay {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard let display = list.displays.first(where: { $0.displayID == number?.uint32Value }) else {
            throw CaptureError.changed
        }
        return display
    }

    // AppKit can have ordered both panels on screen before the corresponding
    // SCWindows appear. Only retry an incomplete list, never a permission or
    // display error. Do not start a stream with either panel still included.
    func scrollFilter(excluding controls: Set<CGWindowID>,
                      query: () async throws -> SCShareableContent) async throws -> SCContentFilter {
        guard controls.count == 2, !controls.contains(kCGNullWindowID) else { throw CaptureError.exclusion }
        for delay in [0, 25, 50, 100, 200] {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            try Task.checkCancellation()
            let list = try await query()
            try Task.checkCancellation()
            let screen = try display(list)
            let excluded = list.windows.filter { controls.contains($0.windowID) }
            if Set(excluded.map(\.windowID)) == controls {
                return SCContentFilter(display: screen, excludingWindows: excluded)
            }
        }
        throw CaptureError.exclusion
    }

    func desktop() async throws -> (CGImage, [CaptureTarget]) {
        guard permission.granted else { throw CaptureError.denied }
        let list = try await content()
        let display = try display(list)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let windows = list.windows.filter { window in
            (window.windowLayer == 0 || window.owningApplication?.processID == getpid()) && window.isOnScreen
                && window.frame.width >= 20 && window.frame.height >= 20 && window.frame.intersects(display.frame)
        }
        // SCShareableContent doesn't promise front-to-back order.
        let order = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                               kCGNullWindowID) as? [[String: Any]] ?? []
        let ids = order.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
        let byID = Dictionary(uniqueKeysWithValues: windows.map { ($0.windowID, $0) })
        let sorted = ids.isEmpty ? windows : ids.compactMap { byID[$0] }
        let targets = sorted.map { window in
            let rect = CGRect(x: window.frame.minX - display.frame.minX, y: display.frame.maxY - window.frame.maxY,
                              width: window.frame.width, height: window.frame.height)
            return CaptureTarget(id: window.windowID, name: window.owningApplication?.applicationName ?? "窗口",
                                 rect: rect.intersection(CGRect(origin: .zero, size: screen.frame.size)))
        }
        let image = try await snapshot(filter, size: screen.frame.size)
        return (image, targets)
    }

    func window(_ id: CGWindowID) async throws -> CGImage {
        let list = try await content()
        guard let target = list.windows.first(where: { $0.windowID == id }) else { throw CaptureError.noWindow }
        return try await snapshot(SCContentFilter(desktopIndependentWindow: target), size: target.frame.size)
    }

    private func configuration(width: Int, height: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        config.showsCursor = false
        config.capturesAudio = false
        config.colorSpaceName = CGColorSpace.sRGB
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.queueDepth = 3
        config.minimumFrameInterval = CMTime(value: 1, timescale: 7)
        if #available(macOS 14, *) { config.ignoreShadowsSingleWindow = true }
        return config
    }

    private func snapshot(_ filter: SCContentFilter, size: CGSize) async throws -> CGImage {
        var scale = screen.backingScaleFactor
        if #available(macOS 14, *), filter.pointPixelScale > 0 { scale = CGFloat(filter.pointPixelScale) }
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w <= 64_000_000 / h else { throw CaptureError.size }
        let config = configuration(width: w, height: h)
        if #available(macOS 14, *) {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        // SCScreenshotManager is unavailable on macOS 13. Stop the stream
        // immediately after receiving the first complete frame.
        var image: CGImage?
        try await frames(filter, config) { frame in
            image = CaptureFrame.image(width: frame.width, height: frame.height, data: frame.bytes as CFData)
            return false
        }
        guard let image else { throw CaptureError.empty }
        return image
    }

    func scroll(_ region: CaptureRegion, excluding controls: Set<CGWindowID>,
                receive: (CaptureFrame) async throws -> Void) async throws {
        let filter = try await scrollFilter(excluding: controls, query: content)
        let w = Int(region.pixels.width), h = Int(region.pixels.height)
        guard w > 0, h > 0, w <= 16_000_000 / h else { throw CaptureError.size }
        let config = configuration(width: w, height: h)
        config.sourceRect = region.sourceRect
        try await frames(filter, config) { frame in
            guard frame.width == w, frame.height == h else { throw CaptureError.changed }
            try await receive(frame)
            return true
        }
    }

    private func frames(_ filter: SCContentFilter, _ config: SCStreamConfiguration,
                        receive: (CaptureFrame) async throws -> Bool) async throws {
        let (frames, continuation) = AsyncThrowingStream<CaptureFrame, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        let output = CaptureOutput(continuation)
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "note-todo.capture.frames", qos: .userInitiated))
        let timeout = Task {
            try await Task.sleep(for: .seconds(6))
            continuation.finish(throwing: CaptureError.timeout)
        }
        defer {
            timeout.cancel()
            continuation.finish()
            stream.stopCapture(completionHandler: nil)
            try? stream.removeStreamOutput(output, type: .screen)
        }
        output.start(stream)
        for try await frame in frames {
            timeout.cancel()
            try Task.checkCancellation()
            if try await !receive(frame) { return }
        }
    }
}

private final class CaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    private let continuation: AsyncThrowingStream<CaptureFrame, Error>.Continuation

    init(_ continuation: AsyncThrowingStream<CaptureFrame, Error>.Continuation) {
        self.continuation = continuation
    }

    // Include stream startup in the first-frame timeout.
    func start(_ stream: SCStream) {
        stream.startCapture { [continuation] error in
            if let error { continuation.finish(throwing: error) }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]], let status = info.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue,
              let buffer = sampleBuffer.imageBuffer, let frame = CaptureFrame(buffer) else { return }
        continuation.yield(frame)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        continuation.finish(throwing: error)
    }
}
