import AppKit
import Darwin

@main
struct OfflineTextChecks {
    static func image(width: Int, count: Int) -> (CGImage, [String]) {
        let height = count * 80
        let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }
        var expected = [String]()
        for i in 0..<count {
            let label = String(format: "第 %03d 行  截图识别  Note %03d  周五提交项目报告", i+1, i+1)
            expected.append(label)
            (label as NSString).draw(at: NSPoint(x: 24, y: height - 56 - i * 80),
                withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
        }
        return (bitmap.makeImage()!, expected)
    }

    static func memory(_ label: String) {
        var r = rusage_info_v4()
        withUnsafeMutablePointer(to: &r) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                precondition(proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) == 0)
            }
        }
        print(label, String(format: "footprint %.1f MiB, peak %.1f MiB",
              Double(r.ri_phys_footprint)/1048576, Double(r.ri_lifetime_max_phys_footprint)/1048576))
    }

    @MainActor static func main() async throws {
        let long = CommandLine.arguments.contains("--long")
        let (page, expected) = image(width: long ? 960 : 1280, count: long ? 150 : 9)
        let clean: (String) -> String = { $0.filter { !$0.isWhitespace } }
        memory("Before")
        for i in 1...(long ? 1 : 6) {
            let begin = Date()
            let text = try await OfflineText.shared.extract(.capture(page))
            let rows = text.components(separatedBy: "\n")
            let matches = zip(rows, expected).filter { clean($0) == clean($1) }.count
            print("run", i, rows.count, "rows", matches, "exact", Date().timeIntervalSince(begin), "seconds")
            precondition(rows.count == expected.count && matches == rows.count)
            memory("After")
        }
        if CommandLine.arguments.contains("--idle") {
            try await Task.sleep(for: .seconds(60))
            memory("Idle 60s")
        }
        let png = NSBitmapImageRep(cgImage: page).representation(using: .png, properties: [:])!
        let decoded = try OfflineText.Input.data(png).decoded()
        precondition(decoded.height == page.height && decoded.width == page.width)
        do {
            _ = try OfflineText.Input.data(Data([0,1,2])).decoded()
            fatalError("invalid image accepted")
        } catch OfflineText.Failure.unreadable {}
        typealias Line = OfflineText.Line
        let a = CGRect(x: 20, y: 1550, width: 70, height: 20)
        var lines = [Line(text: "收", box: a, edge: 0, confidence: 0.99)]
        OfflineText.append([Line(text: "收到", box: a, edge: 80, confidence: 0.90),
                            Line(text: "收到", box: a.offsetBy(dx: 0, dy: 40), edge: 100, confidence: 1)],
                           to: &lines, overlap: 1480..<1720)
        precondition(lines.map(\.text) == ["收到", "收到"])
        print("PASS: OCR, order, image validation, seam correction and repeated messages")
    }
}
