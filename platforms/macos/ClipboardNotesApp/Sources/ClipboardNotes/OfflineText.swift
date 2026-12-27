import Foundation
import ImageIO
import Vision
import CoreML
import CoreText

/// One request at a time. A cancelled task releases its current Vision
/// request at the tile boundary, before another session can start inference.
actor OfflineText {
    static let shared = OfflineText()

    enum Input: Sendable {
        case capture(CGImage)
        case data(Data)
        case file(URL)

        func decoded() throws -> CGImage {
            let source: CGImageSource?
            switch self {
            case .capture(let image): return image
            case .data(let bytes): source = CGImageSourceCreateWithData(bytes as CFData, nil)
            case .file(let url): source = CGImageSourceCreateWithURL(url as CFURL, nil)
            }
            guard let source,
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int,
                  let h = info[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0 else { throw Failure.unreadable }
            guard w <= 32_000_000 / h else { throw Failure.oversize }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h)
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            else { throw Failure.unreadable }
            return image
        }
    }

    enum Failure: LocalizedError {
        case unreadable, oversize, empty
        var errorDescription: String? {
            switch self {
            case .unreadable: return "无法读取该图片，请换一张图片重试。"
            case .oversize: return "图片超过 3200 万像素，请拆分后识别。"
            case .empty: return "没有识别到文字，请放大文字或重新选择区域。"
            }
        }
    }

    struct Line {
        let text: String
        let box: CGRect
        let edge: CGFloat
        let confidence: Float
        var edges: [Double] = []
    }

    // Accurate Vision sometimes gives the same word box for several characters.
    // Use real boundaries wherever they change and font advances within a word.
    private static func characterEdges(_ candidate: VNRecognizedText, _ box: CGRect, _ width: CGFloat) -> [Double] {
        let text = candidate.string
        guard !text.isEmpty, text.utf8.count <= 4096 else { return [] }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text))
        var advances = [0.0], edges: [Double] = []
        var previous: CGRect?
        var start = 0
        func finish(_ right: Double) {
            let left = edges.last ?? box.minX
            let span = advances.last! - advances[start]
            guard span > 0, right > left else { return }
            for i in (start + 1)..<advances.count {
                edges.append(left + (right - left) * (advances[i] - advances[start]) / span)
            }
            start = edges.count
        }
        for i in text.indices {
            let end = text.index(after: i)
            if let r = try? candidate.boundingBox(for: i..<end)?.boundingBox {
                if let previous, r.minX >= previous.maxX - 0.005 * box.width / width,
                   start + 1 < advances.count {
                    finish(min(box.maxX, width * (r.minX + previous.maxX) / 2))
                }
                previous = r
            }
            advances.append(CTLineGetOffsetForStringIndex(line, end.utf16Offset(in: text), nil))
        }
        finish(box.maxX)
        return edges
    }

    // Compare only adjacent tile observations in the overlap. Equal messages
    // at different positions in a conversation must not be collapsed.
    static func append(_ next: [Line], to lines: inout [Line], overlap: Range<CGFloat>) {
        let previous = lines.indices.filter { lines[$0].box.maxY > overlap.lowerBound &&
            lines[$0].box.minY < overlap.upperBound }
        for item in next {
            let b = item.box
            let index = b.minY < overlap.upperBound ? previous.first { i in
                let a = lines[i].box, both = a.intersection(b)
                return !both.isNull && both.height > min(a.height, b.height) * 0.5 &&
                    both.width > min(a.width, b.width) * 0.65
            } : nil
            if let index {
                let old = lines[index]
                if (item.edge >= 32 ? 1 : 0, item.confidence, item.edge) >
                    (old.edge >= 32 ? 1 : 0, old.confidence, old.edge) {
                    lines[index] = item
                }
            } else {
                lines.append(item)
            }
        }
    }

    private func observations(_ tile: CGImage, cpu: Bool) throws -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        if cpu {
            if #available(macOS 14, *) {
                if let device = try request.supportedComputeStageDevices[.main]?.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(device, for: .main)
                }
            } else {
                request.usesCPUOnly = true
            }
        }
        try VNImageRequestHandler(cgImage: tile).perform([request])
        return request.results ?? []
    }

    func extract(_ input: Input, progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> String {
        var lines = try recognize(input, locate: false, progress: progress)
        // Use a stable row anchor, avoiding a non-transitive sort comparator.
        lines.sort { $0.box.midY < $1.box.midY }
        var rows: [String] = []
        var row: [Line] = []
        func flush() {
            rows.append(row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " "))
            row.removeAll(keepingCapacity: true)
        }
        for line in lines {
            if let first = row.first, line.box.midY - first.box.midY > first.box.height * 0.5 { flush() }
            row.append(line)
        }
        flush()
        return rows.joined(separator: "\n")
    }

    func recognize(_ input: Input, locate: Bool = true,
                   progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws -> [Line] {
        try Task.checkCancellation()
        let image = try input.decoded()
        guard image.height > 0, image.width <= 32_000_000 / image.height else { throw Failure.oversize }
        // Bound Vision's temporary buffers without resampling the original pixels.
        let step = 800, margin = 80
        var lines: [Line] = []
        var cpu = false
        let total = (image.height + step - 1) / step
        for i in 0..<total {
            try Task.checkCancellation()
            progress(i + 1, total)
            let top = max(0, i * step - margin)
            let end = min(image.height, (i + 1) * step + margin)
            try autoreleasepool {
                let area = CGRect(x: 0, y: top, width: image.width, height: end - top)
                guard let tile = image.cropping(to: area) else { throw Failure.unreadable }
                let results: [VNRecognizedTextObservation]
                do {
                    results = try observations(tile, cpu: cpu)
                } catch {
                    // A busy accelerator can fail to initialize Vision's execution stream.
                    // Retry once on CPU, keeping the selected device for the remaining tiles.
                    guard !cpu else { throw error }
                    try Task.checkCancellation()
                    cpu = true
                    results = try observations(tile, cpu: true)
                }
                let found = results.compactMap { observation -> Line? in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let b = observation.boundingBox
                    let box = CGRect(x: b.minX * area.width, y: area.minY + (1 - b.maxY) * area.height,
                                     width: b.width * area.width, height: b.height * area.height)
                    return Line(text: candidate.string, box: box, edge: min(1 - b.maxY, b.minY) * area.height,
                                confidence: candidate.confidence, edges: locate ? Self.characterEdges(candidate, box, area.width) : [])
                }
                Self.append(found, to: &lines, overlap: area.minY..<(area.minY + CGFloat(2 * margin)))
            }
        }
        try Task.checkCancellation()
        guard !lines.isEmpty else { throw Failure.empty }
        return lines
    }
}
