import CoreGraphics
import CoreVideo
import Foundation
import ClipboardNotesCore

/// An owned, top-down, tightly packed BGRA8 frame. No IOSurface survives the
/// ScreenCaptureKit callback, even when the matcher is slower than the source.
struct CaptureFrame: Sendable {
    let width: Int
    let height: Int
    let bytes: Data

    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    init?(_ buffer: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0, w <= 64_000_000 / h,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(buffer), row = w * 4
        guard let base = CVPixelBufferGetBaseAddress(buffer), stride >= row else { return nil }
        width = w
        height = h
        if stride == row {
            bytes = Data(bytes: base, count: row * h)
        } else {
            var packed = Data(count: row * h)
            packed.withUnsafeMutableBytes { raw in
                for y in 0..<h {
                    memcpy(raw.baseAddress! + row * y, base + stride * y, row)
                }
            }
            bytes = packed
        }
    }

    static func image(width: Int, height: Int, data: CFData) -> CGImage? {
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: colorSpace, bitmapInfo: .init(rawValue: format),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Owns exactly one Rust session. Never send a borrowed pixel pointer across an
/// actor boundary. During scrolling only a bounded thumbnail goes to AppKit.
actor CaptureStitch {
    struct Update: Sendable {
        let rows: Int32
        let height: Int
        let canUndo: Bool
        let thumbnail: CGImage?
    }

    private final class Storage {
        let handle: UnsafeMutableRawPointer
        init(_ handle: UnsafeMutableRawPointer) { self.handle = handle }
        deinit { cbn_stitch_free(handle) }
    }

    private var storage: Storage?
    private var width = 0
    private var frameHeight = 0
    private var canUndo = false

    func append(_ frame: CaptureFrame) throws -> Update {
        guard frame.width <= 16_000_000 / frame.height else { throw CaptureError.size }
        if let storage {
            guard width == frame.width, frameHeight == frame.height else { throw CaptureError.changed }
            let rows = frame.bytes.withUnsafeBytes {
                cbn_stitch_push(storage.handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
            if rows > 0 { canUndo = true }
            return try update(rows: rows, refresh: rows > 0)
        }
        let handle = frame.bytes.withUnsafeBytes {
            cbn_stitch_new($0.bindMemory(to: UInt8.self).baseAddress, $0.count,
                           UInt32(frame.width), UInt32(frame.height))
        }
        guard let handle else { throw CaptureError.size }
        storage = Storage(handle)
        width = frame.width
        frameHeight = frame.height
        return try update(rows: 0, refresh: true)
    }

    func undo() throws -> Update {
        guard let storage else { throw CaptureError.empty }
        _ = cbn_stitch_undo(storage.handle)
        canUndo = false
        return try update(rows: 0, refresh: true)
    }

    private func pixels() throws -> (UnsafePointer<UInt8>, Int) {
        var height: UInt32 = 0
        guard let storage, let data = cbn_stitch_pixels(storage.handle, &height),
              height > 0, Int(height) <= 32_000_000 / width else { throw CaptureError.empty }
        return (data, Int(height))
    }

    func result() throws -> CGImage {
        let (data, height) = try pixels()
        guard let owned = CFDataCreate(nil, data, width * height * 4),
              let image = CaptureFrame.image(width: width, height: height, data: owned)
        else { throw CaptureError.empty }
        return image
    }

    private func update(rows: Int32, refresh: Bool) throws -> Update {
        let (data, height) = try pixels()
        var thumbnail: CGImage?
        if refresh {
            // Sample directly from the borrowed pixels. A full-size CGImage for
            // every append would retain or copy up to 128 MB per preview.
            let scale = min(1, 288 / Double(width), 360 / Double(height))
            let w = max(1, Int(Double(width) * scale)), h = max(1, Int(Double(height) * scale))
            var bytes = Data(count: w * h * 4)
            bytes.withUnsafeMutableBytes { raw in
                for y in 0..<h {
                    let row = data + (y * height / h) * width * 4
                    for x in 0..<w {
                        memcpy(raw.baseAddress! + (y * w + x) * 4, row + (x * width / w) * 4, 4)
                    }
                }
            }
            thumbnail = CaptureFrame.image(width: w, height: h, data: bytes as CFData)
        }
        return Update(rows: rows, height: height, canUndo: canUndo, thumbnail: thumbnail)
    }
}
