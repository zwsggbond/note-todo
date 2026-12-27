import Foundation

/// File-only operation; callers run this outside the main actor.
enum DesktopShortcut {
    static func create(app: URL, in desktop: URL) throws {
        let manager = FileManager.default
        let destination = desktop.appendingPathComponent("note-todo.alias")
        let temporary = desktop.appendingPathComponent(".clipboard-notes-\(UUID().uuidString).alias")
        defer { try? manager.removeItem(at: temporary) }
        let bookmark = try app.bookmarkData(options: .suitableForBookmarkFile,
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: temporary)
        // moveItem refuses existing files, unlike writing bookmark data directly.
        try manager.moveItem(at: temporary, to: destination)
    }
}
