//
//  ClipboardMonitor.swift
//  ClipboardNotes
//
//  剪贴板监听器
//

import AppKit

/// 剪贴板监听器
/// 参考 DESIGN.md 6.1 节：500ms 轮询 changeCount
@MainActor
final class ClipboardMonitor {

    /// 当前活动实例（供设置视图访问）
    static weak var shared: ClipboardMonitor?

    // MARK: - 属性
    
    private let pasteboard: NSPasteboard
    private var started = false
    private var timer: Timer?
    private var lastChangeCount: Int = 0
    private var isPaused = false

    /// 轮询间隔（秒），默认 0.5
    private var pollInterval: TimeInterval = 0.5
    
    /// 新内容回调
    var onNewContent: ((String, String?) -> Void)?
    var onNewImage: ((Data) -> Void)?

    /// Ignore only this exact write; a subsequent external copy is still captured.
    func ignoreCurrentClipboard() {
        lastChangeCount = pasteboard.changeCount
    }

    static func write(content: String, kind: String, to pasteboard: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        if kind == "image" {
            guard let data = Data(base64Encoded: content), NSImage(data: data) != nil else { return false }
            item.setData(data, forType: .png)
        } else {
            item.setString(content, forType: .string)
        }
        pasteboard.clearContents()
        let success = pasteboard.writeObjects([item])
        if success && pasteboard.name == shared?.pasteboard.name {
            shared?.ignoreCurrentClipboard()
        }
        return success
    }
    
    // MARK: - 生命周期
    
    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        ClipboardMonitor.shared = self
    }

    isolated deinit { timer?.invalidate() }

    func start() {
        guard !started else { return }
        started = true
        updateTimer()
    }

    private func updateTimer() {
        // When resuming, ignore what was copied during the pause. An interval
        // change keeps the current baseline so a pending copy is not lost.
        if timer == nil && started && !isPaused { lastChangeCount = pasteboard.changeCount }
        timer?.invalidate()
        timer = nil
        guard started, !isPaused else { return }
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkClipboard() }
        }
    }

    func setPollInterval(_ interval: TimeInterval) {
        let next = max(0.2, interval)
        guard next != pollInterval else { return }
        pollInterval = next
        if timer != nil { updateTimer() }
    }

    func stop() {
        started = false
        updateTimer()
    }

    func togglePause() { setPaused(!isPaused) }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        updateTimer()
    }

    /// 是否暂停中
    var paused: Bool { isPaused }
    
    /// 是否正在监听
    var isMonitoring: Bool {
        return timer != nil && !isPaused
    }
    
    // MARK: - 私有方法
    
    private func checkClipboard() {
        guard !isPaused else { return }
        
        let currentCount = pasteboard.changeCount
        
        // 检查是否有变化
        guard currentCount != lastChangeCount else { return }
        
        lastChangeCount = currentCount

        // Normalize bitmap clipboard representations to PNG for storage and reuse.
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
           data.count <= 20 * 1024 * 1024,
           let bitmap = NSBitmapImageRep(data: data),
           let png = bitmap.representation(using: .png, properties: [:]),
           png.count <= 20 * 1024 * 1024 {
            onNewImage?(png)
            return
        }
        
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            onNewContent?(text, NSWorkspace.shared.frontmostApplication?.localizedName)
        }
    }
}

@MainActor
enum ScreenshotClipboard {
    static func fitsHistory(_ image: CGImage, png: Data) -> Bool {
        image.height > 0 && image.width <= 16_000_000 / image.height && png.count <= 20 * 1024 * 1024
    }

    // The capture source already bounds the image. Only history has the smaller budget.
    static func write(_ image: CGImage, to pasteboard: NSPasteboard = .general) -> Data? {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return nil }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return nil }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { return nil }
        if pasteboard.name == NSPasteboard.general.name { ClipboardMonitor.shared?.ignoreCurrentClipboard() }
        return png
    }
}
