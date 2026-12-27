import Foundation

@main
struct DesktopShortcutChecks {
    static func main() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("cbn-shortcut-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let app = root.appendingPathComponent("中文 应用.app")
        let desktop = root.appendingPathComponent("Desktop")
        try manager.createDirectory(at: app, withIntermediateDirectories: true)
        try manager.createDirectory(at: desktop, withIntermediateDirectories: true)
        let destination = desktop.appendingPathComponent("note-todo.alias")
        try DesktopShortcut.create(app: app, in: desktop)
        let bookmark = try URL.bookmarkData(withContentsOf: destination)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                               relativeTo: nil, bookmarkDataIsStale: &stale)
        precondition(resolved.resolvingSymlinksInPath() == app.resolvingSymlinksInPath())
        let original = try Data(contentsOf: destination)
        do {
            try DesktopShortcut.create(app: app, in: desktop)
            fatalError("Existing desktop file was overwritten")
        } catch {
            let retained = try Data(contentsOf: destination)
            precondition(retained == original)
        }
        let files = try manager.contentsOfDirectory(atPath: desktop.path)
        precondition(files == ["note-todo.alias"], "Temporary alias leaked")
        do {
            try DesktopShortcut.create(app: app, in: root.appendingPathComponent("missing"))
            fatalError("Invalid desktop destination succeeded")
        } catch { }
        print("PASS: alias resolves, existing file preserved, temporary file cleaned, invalid destination fails")
    }
}
