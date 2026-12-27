//
//  RustCore.swift
//  ClipboardNotes
//
//  Rust 核心 FFI 封装
//

import Foundation
import ClipboardNotesCore

/// 历史条目数据模型
struct HistoryItem: Equatable, Sendable {
    let id: String
    let content: String
    let preview: String
    let timestamp: Date
    var isFavorite: Bool
    var kind: String = "text"
}

extension Notification.Name {
    static let clipboardHistoryDeleted = Notification.Name("clipboardHistoryDeleted")
    static let clipboardFavoritesChanged = Notification.Name("clipboardFavoritesChanged")
}

/// Rust 核心封装
/// 注意：@unchecked Sendable 用于绕过 Swift 6 并发模型限制
/// 实际线程安全由内部 DispatchQueue 保证
final class RustCore: @unchecked Sendable {
    static let shared = RustCore()
    
    private var handle: UnsafeMutableRawPointer?
    private let queue = DispatchQueue(label: "com.clipboardnotes.core", qos: .utility)
    
    private init() {
        // 数据库路径
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dbDir = appSupport.appendingPathComponent("ClipboardNotes", isDirectory: true)
        let dbPath = dbDir.appendingPathComponent("clipboard_notes.db").path
        
        handle = cbn_init_managed(dbPath)
    }

    var storagePath: String {
        queue.sync {
            guard let handle, let path = cbn_storage_path(handle) else { return "存储位置不可用" }
            defer { cbn_free_string(path) }
            return String(cString: path)
        }
    }

    func moveStorage(to directory: URL) -> Bool {
        queue.sync {
            guard let handle else { return false }
            return directory.path.withCString { cbn_move_storage(handle, $0) == CbnSuccess }
        }
    }

    deinit {
        if let handle = handle {
            cbn_destroy(handle)
        }
    }
    
    /// 是否可用
    var isAvailable: Bool {
        return handle != nil
    }
    
    /// 添加剪贴板文本
    func addClipboardImage(_ data: Data) -> Bool {
        guard let handle, data.count <= 20 * 1024 * 1024 else { return false }
        return queue.sync {
            data.base64EncodedString().withCString { cbn_add_clipboard_image(handle, $0) == CbnSuccess }
        }
    }

    func addClipboardText(_ text: String, sourceApp: String?) -> Bool {
        guard let handle = handle else { return false }
        
        return queue.sync {
            text.withCString { textPtr in
                if let app = sourceApp {
                    app.withCString { appPtr in
                        cbn_add_clipboard_text(handle, textPtr, appPtr) == CbnSuccess
                    }
                } else {
                    cbn_add_clipboard_text(handle, textPtr, nil) == CbnSuccess
                }
            }
        }
    }

    /// 应用历史保留上限，并立即清理超出的未收藏记录。
    @discardableResult
    func trimHistory(to limit: Int) -> Bool {
        guard let handle = handle else { return false }
        return queue.sync { cbn_trim_history(handle, Int32(max(1, limit))) == CbnSuccess }
    }
    
    /// 创建便签
    func createNote(body: String) -> String? {
        // A C string cannot carry embedded NUL; reject instead of truncating.
        guard let handle = handle, !body.utf8.contains(0) else { return nil }

        return queue.sync {
            body.withCString { bodyPtr in
                guard let idPtr = cbn_create_note(handle, bodyPtr) else {
                    return nil
                }
                defer { cbn_free_string(idPtr) }
                return String(cString: idPtr)
            }
        }
    }

    /// 获取全部便签（JSON）
    func getNotes() -> String? {
        guard let handle = handle else { return nil }
        return queue.sync {
            guard let jsonPtr = cbn_get_notes(handle) else { return nil }
            defer { cbn_free_string(jsonPtr) }
            return String(cString: jsonPtr)
        }
    }

    /// 删除便签
    func deleteNote(id: String) -> Bool {
        guard let handle = handle else { return false }
        return queue.sync {
            id.withCString { idPtr in
                cbn_delete_note(handle, idPtr) == CbnSuccess
            }
        }
    }

    enum HistoryScope { case recent, unstarred, favorites }

    static func sharedHistory(favorites: Bool) -> [HistoryItem]? {
        shared.searchHistory(query: "", limit: 5000, scope: favorites ? .favorites : .unstarred)
    }

    // Rust lends each UTF-8 slice only for this synchronous callback. Copy it
    // directly into Swift storage, including embedded NULs and complete images.
    private static let collectHistory: CbnHistoryVisitor = { context, entry in
        guard let context, let row = entry?.pointee else { return }
        func string(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> String {
            String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
        }
        context.assumingMemoryBound(to: [HistoryItem].self).pointee.append(HistoryItem(
            id: string(row.id, row.id_len), content: string(row.content, row.content_len),
            preview: string(row.preview, row.preview_len),
            timestamp: Date(timeIntervalSince1970: Double(row.timestamp) / 1000),
            isFavorite: row.is_favorite != 0, kind: string(row.kind, row.kind_len)
        ))
    }

    func searchHistory(query: String, limit: Int32, scope: HistoryScope) -> [HistoryItem]? {
        guard let handle, !query.utf8.contains(0) else { return nil }
        return queue.sync {
            var items: [HistoryItem] = []
            let status = withUnsafeMutablePointer(to: &items) { context in
                switch scope {
                case .recent: cbn_visit_history(handle, query, limit, Self.collectHistory, context)
                case .unstarred: cbn_visit_unstarred(handle, query, limit, Self.collectHistory, context)
                case .favorites: cbn_visit_favorites(handle, query, limit, Self.collectHistory, context)
                }
            }
            return status == CbnSuccess ? items : nil
        }
    }

    /// 保存便签
    func saveNote(id: String, content: String) -> Bool {
        guard let handle = handle,
              !id.utf8.contains(0), !content.utf8.contains(0) else { return false }

        return queue.sync {
            id.withCString { idPtr in
                content.withCString { bodyPtr in
                    cbn_save_note(handle, idPtr, bodyPtr) == CbnSuccess
                }
            }
        }
    }

    func setNoteColor(id: String, color: String) -> Bool {
        guard let handle, !id.utf8.contains(0), !color.utf8.contains(0) else { return false }
        return queue.sync {
            cbn_set_note_color(handle, id, color) == CbnSuccess
        }
    }

    /// 将便签移动到目标之前；nil 表示末尾
    func moveNote(id: String, beforeID: String?) -> Bool {
        guard let handle = handle,
              !id.utf8.contains(0), beforeID?.utf8.contains(0) != true else { return false }

        return queue.sync {
            id.withCString { idPtr in
                if let beforeID = beforeID {
                    return beforeID.withCString { beforePtr in
                        cbn_move_note(handle, idPtr, beforePtr) == CbnSuccess
                    }
                }
                return cbn_move_note(handle, idPtr, nil) == CbnSuccess
            }
        }
    }
    
    func deleteHistoryEntry(id: String) -> Bool {
        guard let handle, !id.isEmpty, !id.utf8.contains(0) else { return false }
        return queue.sync {
            id.withCString { cbn_delete_history_entry(handle, $0) == CbnSuccess }
        }
    }

    func setHistoryFavorite(id: String, favorite: Bool) -> Bool {
        guard let handle, !id.isEmpty, !id.utf8.contains(0) else { return false }
        return queue.sync {
            id.withCString { cbn_set_history_favorite(handle, $0, favorite ? 1 : 0) == CbnSuccess }
        }
    }

    /// 获取历史数量
    func getHistoryCount() -> Int64 {
        guard let handle = handle else { return -1 }
        return cbn_get_history_count(handle)
    }

    /// 清空剪贴板历史
    @discardableResult
    func clearHistory() -> Bool {
        guard let handle = handle else { return false }
        return queue.sync {
            cbn_clear_history(handle) == CbnSuccess
        }
    }
    
    /// 获取版本
    var version: String {
        guard let versionPtr = cbn_version() else {
            return "unknown"
        }
        return String(cString: versionPtr)
    }
}
