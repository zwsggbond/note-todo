import AppKit

@main
struct ClipboardPerformanceChecks {
    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let rows = (0..<1000).map { index in
            HistoryItem(id: "item-\(index)", content: String(repeating: "剪贴板性能回归 abc \(index) ", count: 20),
                        preview: "记录 \(index)", timestamp: Date(timeIntervalSince1970: Double(1000 - index)),
                        isFavorite: index % 5 == 0)
        }
        var reads = 0
        let start = CFAbsoluteTimeGetCurrent()
        let view = ClipboardView(loadHistoryOnStart: true, historySearch: { scope in
            reads += 1
            return rows.filter { $0.isFavorite == scope }
        }, saveFavorite: { _, _ in true })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 468, height: 500),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.layoutSubtreeIfNeeded()
        let loadMS = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let scope = descendants(view).compactMap { $0 as? NSSegmentedControl }.first!
        var switches: [Double] = [], searches: [Double] = []
        for _ in 0..<10 {
            for segment in [1, 0] {
                let begin = CFAbsoluteTimeGetCurrent()
                scope.selectedSegment = segment
                scope.sendAction(scope.action, to: scope.target)
                view.layoutSubtreeIfNeeded()
                switches.append((CFAbsoluteTimeGetCurrent() - begin) * 1000)
                precondition(view.count == (segment == 1 ? 200 : 800))
            }
            for query in ["abc 999", ""] {
                let begin = CFAbsoluteTimeGetCurrent()
                view.filter(query: query)
                view.layoutSubtreeIfNeeded()
                searches.append((CFAbsoluteTimeGetCurrent() - begin) * 1000)
                precondition(view.count == (query.isEmpty ? 800 : 1))
            }
        }
        let cards = descendants(view).filter { $0 is ClipboardCardView }.count
        func p95(_ values: [Double]) -> Double { values.sorted()[Int(ceil(Double(values.count) * 0.95)) - 1] }
        print(String(format: "1000 rows: load %.2f ms; scope p95 %.2f ms; search p95 %.2f ms; reads %d; attached cards %d",
                     loadMS, p95(switches), p95(searches), reads, cards))
        if CommandLine.arguments.contains("--verify-bounds") {
            precondition(reads == 2, "Repeated scope switches must reuse their data")
            precondition(cards < 24, "Only visible rows plus a small buffer may own views")
            let scroll = descendants(view).compactMap { $0 as? NSScrollView }.first!
            let firstCard = descendants(view).compactMap { $0 as? ClipboardCardView }.first { card in
                descendants(card).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "记录 1" }
            }!
            let focusedButton = descendants(firstCard).compactMap { $0 as? NSButton }.first {
                $0.accessibilityLabel() == "收藏这条记录"
            }!
            precondition(window.makeFirstResponder(focusedButton))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentView!.bounds.height - scroll.contentView.bounds.height))
            scroll.reflectScrolledClipView(scroll.contentView)
            view.layoutSubtreeIfNeeded()
            precondition(descendants(view).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "记录 999" },
                         "The last record must remain reachable by scrolling")
            precondition(window.firstResponder === focusedButton)
            precondition(descendants(firstCard).compactMap { $0 as? NSTextField }.contains { $0.stringValue == "记录 1" },
                         "Scrolling must not rebind the focused row to different content")
            focusedButton.performClick(nil)
            precondition(view.count == 799 && window.firstResponder === scope,
                         "Removing the focused row must return focus to the scope control")
            view.filter(query: "abc 999")
            precondition(view.count == 1 && scroll.contentView.bounds.minY == 0)
            view.filter(query: "")
            for width in [320.0, 600.0] {
                window.setContentSize(NSSize(width: width, height: 900))
                view.layoutSubtreeIfNeeded()
                precondition(descendants(view).filter { $0 is ClipboardCardView }.count < 24)
            }
            print("PASS: viewport bounds, last-row scrolling, recycled button identity, focus restoration and resize")
        }
    }

    @MainActor
    private static func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}
