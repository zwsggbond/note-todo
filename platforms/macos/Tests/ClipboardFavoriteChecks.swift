import AppKit

@main
struct ClipboardFavoriteChecks {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        var failed = true
        let retry = ClipboardView(loadHistoryOnStart: true, historySearch: { _ in failed ? nil : [] })
        let retryButton = descendants(retry).compactMap { $0 as? NSButton }.first { $0.title == "重新加载" }!
        precondition(!retryButton.isHidden && retry.count == 0)
        failed = false
        retryButton.performClick(nil)
        precondition(retryButton.isHidden && descendants(retry).compactMap { $0 as? NSTextField }.contains {
            !$0.isHidden && $0.stringValue == "暂无剪贴板记录"
        })
        let store = FavoriteStore()
        let view = ClipboardView(loadHistoryOnStart: true,
                                 historySearch: { store.search(favoritesOnly: $0) },
                                 saveFavorite: { store.save(id: $0, favorite: $1) })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 468, height: 360),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.backgroundColor = Theme.background
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let scope = descendants(view).compactMap { $0 as? NSSegmentedControl }.first!
        precondition(view.count == 1 && !view.isShowingFavorites)
        let normalCard = card(in: view, preview: "常用文本")
        let star = button(in: normalCard, label: "收藏这条记录")
        precondition(star.frame.width >= 24 && star.frame.height >= 24)
        star.performClick(nil)
        precondition(store.rows[0].isFavorite)
        precondition(star.accessibilityLabel() == "取消收藏这条记录")
        precondition(star.accessibilityValue() as? String == "已收藏")
        precondition(view.count == 0 && normalCard.isHidden, "Favoriting moves the row out of All immediately")

        // Search the full body, and keep the query when switching scope.
        view.filter(query: "正文末尾关键字")
        precondition(view.count == 0, "Searching All must not reveal favorites")
        select(scope, 1)
        precondition(view.isShowingFavorites && view.count == 1 && store.lastScope)
        view.filter(query: "")
        precondition(view.count == 3)
        let savedCard = card(in: view, preview: "常用文本")
        button(in: savedCard, label: "取消收藏这条记录").performClick(nil)
        precondition(!store.rows[0].isFavorite && view.count == 2 && savedCard.isHidden)

        // A failed write leaves the star and list untouched.
        store.failSave = true
        let retained = card(in: view, preview: "长文本摘要")
        button(in: retained, label: "取消收藏这条记录").performClick(nil)
        precondition(store.rows[1].isFavorite && view.count == 2)
        store.failSave = false
        store.failSearch = true
        precondition(!view.reloadHistory(), "Failed refresh must retain the current list and invalidate snapshots")
        select(scope, 0)
        precondition(scope.selectedSegment == 1 && view.isShowingFavorites && view.count == 2)
        store.failSearch = false

        view.filter(query: "iVBOR")
        precondition(view.count == 0, "Image encodings must not be searched as text")
        view.filter(query: "没有此内容")
        precondition(view.count == 0)
        precondition(descendants(view).compactMap { $0 as? NSTextField }.contains {
            !$0.isHidden && $0.stringValue == "没有找到匹配的内容"
        })
        view.filter(query: "")
        try snapshot(view, name: "clipboard-favorites")
        select(scope, 0)
        precondition(view.count == 1 && !view.isShowingFavorites)
        precondition(!card(in: view, preview: "常用文本").isHidden, "Unfavoriting restores the row to All")
        try snapshot(view, name: "clipboard-all")

        // Repeated copies preserve the complete payload and favorite state.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        for row in store.rows where row.isFavorite {
            for _ in 0..<3 {
                precondition(ClipboardMonitor.write(content: row.content, kind: row.kind, to: pasteboard))
                if row.kind == "image" {
                    precondition(pasteboard.data(forType: .png) == Data(base64Encoded: row.content))
                } else {
                    precondition(pasteboard.string(forType: .string) == row.content)
                }
            }
        }
        precondition(store.rows.filter(\.isFavorite).count == 2)

        // Newly arriving ordinary history stays hidden in the favorites scope.
        select(scope, 1)
        view.addItem(HistoryItem(id: "new", content: "new", preview: "new", timestamp: Date(), isFavorite: false))
        precondition(view.count == 2)
        let scroll = descendants(view).compactMap { $0 as? NSScrollView }.first!
        scroll.scrollerStyle = .legacy
        window.setContentSize(NSSize(width: 320, height: 360))
        view.layoutSubtreeIfNeeded()
        for i in 0..<4 {
            view.addItem(HistoryItem(id: "extra-\(i)", content: "sample-\(i)", preview: "sample-\(i)",
                                     timestamp: Date(), isFavorite: true))
        }
        for width in [320.0, 468.0] {
            window.setContentSize(NSSize(width: width, height: 360))
            view.layoutSubtreeIfNeeded()
            for card in descendants(view).compactMap({ $0 as? ClipboardCardView }) where !card.isHidden {
                precondition(card.frame.maxX <= scroll.contentView.bounds.width,
                             "The scrollbar must not cover the trailing edge of a preview")
                let buttons = descendants(card).compactMap { $0 as? NSButton }
                let isImage = descendants(card).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "图片" }
                precondition(buttons.count == 4)
                precondition(buttons.filter { !$0.isHidden }.count == (isImage ? 4 : 3))
                precondition(buttons.first { $0.accessibilityLabel() == "提取图片文字" }?.isHidden == !isImage)
                for button in buttons {
                    precondition(button.frame.minX >= 0 && button.frame.maxX <= card.bounds.width)
                }
            }
        }
        print("Clipboard favorites: stars, scoped search, failure retention, repeated text/image copy and narrow layout passed")
    }

    @MainActor
    private static func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @MainActor
    private static func card(in view: NSView, preview: String) -> ClipboardCardView {
        descendants(view).compactMap { $0 as? ClipboardCardView }.first { card in
            descendants(card).compactMap { $0 as? NSTextField }.contains { $0.stringValue == preview }
        }!
    }

    @MainActor
    private static func button(in view: NSView, label: String) -> NSButton {
        descendants(view).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }!
    }

    @MainActor
    private static func select(_ control: NSSegmentedControl, _ segment: Int) {
        control.selectedSegment = segment
        control.sendAction(control.action, to: control.target)
    }

    @MainActor
    private static func snapshot(_ view: NSView, name: String) throws {
        guard CommandLine.arguments.count > 1 else { return }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("\(name).png"))
    }
}

@MainActor
private final class FavoriteStore {
    var rows = [
        HistoryItem(id: "normal", content: "常用文本", preview: "常用文本", timestamp: Date(), isFavorite: false),
        HistoryItem(id: "long", content: String(repeating: "长文本", count: 80) + "正文末尾关键字",
                    preview: "长文本摘要", timestamp: Date(), isFavorite: true),
        HistoryItem(id: "image", content: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=",
                    preview: "图片", timestamp: Date(), isFavorite: true, kind: "image")
    ]
    var failSave = false, failSearch = false, lastScope = false

    func search(favoritesOnly: Bool) -> [HistoryItem]? {
        guard !failSearch else { return nil }
        lastScope = favoritesOnly
        return rows.filter { $0.isFavorite == favoritesOnly }
    }

    func save(id: String, favorite: Bool) -> Bool {
        guard !failSave, let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        rows[index].isFavorite = favorite
        return true
    }
}
