//
//  NoteWindow.swift
//  ClipboardNotes
//
//  便签窗口
//

import AppKit

/// 便签窗口
/// 参考 DESIGN.md 4.4 节：桌面便签
class NoteWindow: NSWindow {
    
    // MARK: - 属性
    
    private let noteId: String
    private var textView: NSTextView!
    private var scrollView: NSScrollView!
    
    /// 内容变化回调（防抖保存）
    var onContentChanged: ((String) -> Void)?
    
    /// 窗口关闭回调
    var onClose: (() -> Void)?
    
    // MARK: - 初始化
    
    init(noteId: String, content: String, frame: NSRect) {
        self.noteId = noteId
        
        super.init(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        
        setupWindow()
        setupContent(content: content)
    }
    
    // MARK: - 配置
    
    private func setupWindow() {
        // 窗口属性
        title = "便签"
        isOpaque = false
        backgroundColor = NSColor(named: "NoteBackground") ?? NSColor(red: 1.0, green: 0.98, blue: 0.8, alpha: 0.95)
        hasShadow = true
        
        // 最小尺寸
        minSize = NSSize(width: 200, height: 150)
        
        // 关闭行为：隐藏而非删除
        isReleasedWhenClosed = false
        
        // 成为 key window 时才激活应用
        hidesOnDeactivate = false
    }
    
    private func setupContent(content: String) {
        // 滚动视图
        scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        
        // 文本视图
        textView = NSTextView()
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.backgroundColor = .clear
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.string = content
        
        scrollView.documentView = textView
        contentView = scrollView
        
        // 监听文本变化
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(textDidChange),
            name: NSText.didChangeNotification,
            object: textView
        )
    }
    
    // MARK: - 事件
    
    @objc private func textDidChange() {
        // 防抖保存（300ms）
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveContent), object: nil)
        perform(#selector(saveContent), with: nil, afterDelay: 0.3)
    }
    
    @objc private func saveContent() {
        onContentChanged?(textView.string)
    }
    
    override func close() {
        // 保存最后内容
        saveContent()
        onClose?()
        super.close()
    }
    
    override func performClose(_ sender: Any?) {
        // 自定义关闭行为：保存并隐藏
        saveContent()
        orderOut(nil)
    }
    
    // MARK: - 公开方法
    
    /// 获取当前内容
    var currentContent: String {
        return textView.string
    }
    
    /// 设置窗口颜色主题
    func setColorTheme(_ theme: String) {
        switch theme {
        case "yellow":
            backgroundColor = NSColor(red: 1.0, green: 0.98, blue: 0.8, alpha: 0.95)
        case "blue":
            backgroundColor = NSColor(red: 0.85, green: 0.92, blue: 1.0, alpha: 0.95)
        case "green":
            backgroundColor = NSColor(red: 0.88, green: 0.98, blue: 0.88, alpha: 0.95)
        case "pink":
            backgroundColor = NSColor(red: 1.0, green: 0.92, blue: 0.92, alpha: 0.95)
        default:
            backgroundColor = NSColor(red: 1.0, green: 0.98, blue: 0.8, alpha: 0.95)
        }
    }
    
    /// 切换置顶
    func toggleAlwaysOnTop() {
        level = level == .floating ? .normal : .floating
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

// MARK: - 便签管理器

/// 便签管理器
/// 窗口与集合仅在主线程访问，数据库写入仍走串行队列。
@MainActor
final class NoteManager {
    static let shared = NoteManager()
    
    private var notes: [String: NoteWindow] = [:]
    private var saveQueue = DispatchQueue(label: "com.clipboardnotes.notes", qos: .utility)
    
    private init() {}
    
    /// 创建或显示便签
    func showNote(id: String, content: String, frame: NSRect? = nil) {
        if let existing = notes[id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        
        let defaultFrame = frame ?? NSRect(x: 100, y: 100, width: 280, height: 220)
        let note = NoteWindow(noteId: id, content: content, frame: defaultFrame)
        
        note.onContentChanged = { [weak self] newContent in
            self?.saveNote(id: id, content: newContent)
        }
        
        note.onClose = { [weak self] in
            self?.notes.removeValue(forKey: id)
        }
        
        notes[id] = note
        note.makeKeyAndOrderFront(nil)
    }
    
    /// 创建新便签（从剪贴板或空白）
    func createNewNote() {
        // 尝试从剪贴板创建
        var content = ""
        if let clipboardText = NSPasteboard.general.string(forType: .string), !clipboardText.isEmpty {
            content = clipboardText
        }
        
        // 创建便签记录
        guard let noteId = RustCore.shared.createNote(body: content) else {
            print("创建便签失败")
            return
        }
        
        // 在屏幕中心显示
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let noteFrame = NSRect(
            x: screenFrame.midX - 140,
            y: screenFrame.midY - 110,
            width: 280,
            height: 220
        )
        
        showNote(id: noteId, content: content, frame: noteFrame)
    }
    
    /// 保存便签（异步）
    private func saveNote(id: String, content: String) {
        saveQueue.async {
            let success = RustCore.shared.saveNote(id: id, content: content)
            if success {
                print("便签已保存: \(id)")
            } else {
                print("便签保存失败: \(id)")
            }
        }
    }
    
    /// 关闭所有便签
    func closeAll() {
        notes.values.forEach { $0.close() }
        notes.removeAll()
    }
    
    /// 获取所有便签 ID
    var allNoteIds: [String] {
        return Array(notes.keys)
    }
}
