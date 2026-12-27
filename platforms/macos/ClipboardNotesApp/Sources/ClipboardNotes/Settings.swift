//
//  Settings.swift
//  ClipboardNotes
//
//  设置管理（UserDefaults 持久化）
//

import Foundation
import CoreFoundation

enum PanelDisplayMode: Int, CaseIterable, Sendable {
    case edge, fixed

    var title: String { ["边缘唤起", "固定展示"][rawValue] }
}

/// Stable persisted order shared with Windows. Coordinates use AppKit's bottom-left origin.
enum RevealPosition: Int, CaseIterable, Sendable {
    case top, bottom, left, right, topLeft, topRight, bottomLeft, bottomRight, center

    // The center is a display position, never a hover trigger.
    static let edgePositions = allCases.filter { $0 != .center }

    var title: String {
        ["顶部中央", "底部中央", "左侧中央", "右侧中央", "左上角", "右上角", "左下角", "右下角", "屏幕中央"][rawValue]
    }
    var anchor: CGPoint {
        [CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0),
         CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5),
         CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1),
         CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0.5, y: 0.5)][rawValue]
    }
    func contains(_ point: CGPoint, in screen: CGRect, span: CGFloat, topDepth: CGFloat = 24) -> Bool {
        guard point.x >= screen.minX, point.x <= screen.maxX,
              point.y >= screen.minY, point.y <= screen.maxY else { return false }
        let a = anchor
        let x = screen.minX + screen.width * a.x
        let y = screen.minY + screen.height * a.y
        let horizontal = a.y != 0.5 && abs(point.x - x) <= span / 2 &&
            abs(point.y - y) <= (a.y == 1 ? topDepth : 24)
        let vertical = a.x != 0.5 && abs(point.y - y) <= span / 2 && abs(point.x - x) <= 24
        return horizontal || vertical
    }
    func panelFrame(in area: CGRect, size: CGSize) -> CGRect {
        let width = min(size.width, max(1, area.width - 16))
        let height = min(size.height, max(1, area.height - 16))
        return CGRect(x: area.minX + (area.width - width) * anchor.x,
                      y: area.minY + (area.height - height) * anchor.y,
                      width: width, height: height)
    }
}

/// 应用设置
final class AppSettings: @unchecked Sendable {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let paused = "clipboard.paused"
        static let pollInterval = "clipboard.pollInterval"
        static let historyLimit = "clipboard.historyLimit"
        static let launchAtLogin = "app.launchAtLogin"
        static let clipboardShortcut = "clipboard.shortcut"
        static let clipboardFeatureEnabled = "features.clipboard.enabled"
        static let topReveal = "panel.topReveal"
        static let topRevealDelay = "panel.topRevealDelay"
        static let topHideDelay = "panel.topHideDelay"
        static let panelAlwaysOnTop = "panel.alwaysOnTop"
        static let fullscreenRevealGuard = "panel.fullscreenRevealGuard"
        static let notePanelWidth = "panel.notePanelWidth"
        static let notePanelHeight = "panel.notePanelHeight"
    }

    static let minimumNotePanelWidth = 320.0
    static let maximumNotePanelWidth = 600.0
    static let minimumNotePanelHeight = 200.0
    static let maximumNotePanelHeight = 900.0
    static let minimumPanelDelay = 0.0
    static let maximumPanelDelay = 10.0

    /// 未保存或无法识别的主题回退到默认海蓝。
    var themeStyle: ThemeStyle {
        get { ThemeStyle(rawValue: defaults.string(forKey: "appearance.theme") ?? "") ?? .ocean }
        set { defaults.set(newValue.rawValue, forKey: "appearance.theme") }
    }

    /// 剪贴板是一项可选功能。未保存过设置时默认关闭，保留已有显式选择。
    var clipboardFeatureEnabled: Bool {
        get { defaults.object(forKey: Key.clipboardFeatureEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.clipboardFeatureEnabled) }
    }

    /// 主面板宽度（pt）；保存整数 pt，面板会在当前屏幕空间不足时自行收窄。
    var notePanelWidth: Double {
        get {
            guard defaults.object(forKey: Key.notePanelWidth) != nil else { return 404 }
            return min(max(defaults.double(forKey: Key.notePanelWidth), Self.minimumNotePanelWidth),
                       Self.maximumNotePanelWidth)
        }
        set {
            let width = min(max(newValue.rounded(), Self.minimumNotePanelWidth), Self.maximumNotePanelWidth)
            defaults.set(width, forKey: Key.notePanelWidth)
        }
    }

    /// 主面板高度（pt）；屏幕空间不足时面板会自动缩小到可见区域。
    var notePanelHeight: Double {
        get {
            guard defaults.object(forKey: Key.notePanelHeight) != nil else { return 600 }
            return min(max(defaults.double(forKey: Key.notePanelHeight), Self.minimumNotePanelHeight),
                       Self.maximumNotePanelHeight)
        }
        set {
            let height = min(max(newValue.rounded(), Self.minimumNotePanelHeight), Self.maximumNotePanelHeight)
            defaults.set(height, forKey: Key.notePanelHeight)
        }
    }

    /// 由调用方在快捷键注册成功后保存；读取失败时不改写原设置。
    subscript(command: CaptureCommand) -> ClipboardShortcut {
        get {
            guard let data = defaults.data(forKey: "capture.shortcut." + command.rawValue),
                  let value = try? JSONDecoder().decode(ClipboardShortcut.self, from: data),
                  value.isValid else { return command.preset }
            return value
        }
        set {
            guard newValue.isValid, let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: "capture.shortcut." + command.rawValue)
        }
    }

    var clipboardShortcut: ClipboardShortcut {
        get {
            guard let data = defaults.data(forKey: Key.clipboardShortcut),
                  let shortcut = try? JSONDecoder().decode(ClipboardShortcut.self, from: data),
                  shortcut.isValid else {
                return .defaultValue
            }
            return shortcut
        }
        set {
            guard newValue.isValid,
                  let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.clipboardShortcut)
        }
    }

    /// 是否暂停剪贴板采集
    var clipboardPaused: Bool {
        get { defaults.bool(forKey: Key.paused) }
        set { defaults.set(newValue, forKey: Key.paused) }
    }

    /// 剪贴板轮询间隔（秒）
    var pollInterval: Double {
        get {
            let v = defaults.double(forKey: Key.pollInterval)
            return v > 0 ? v : 0.5
        }
        set { defaults.set(newValue, forKey: Key.pollInterval) }
    }

    /// 历史保留上限
    var historyLimit: Int {
        get {
            let v = defaults.integer(forKey: Key.historyLimit)
            return v > 0 ? v : 1000
        }
        set { defaults.set(newValue, forKey: Key.historyLimit) }
    }

    /// 开机启动
    var launchAtLogin: Bool {
        get { defaults.bool(forKey: Key.launchAtLogin) }
        set { defaults.set(newValue, forKey: Key.launchAtLogin) }
    }

    var topAutoHide: Bool {
        get { defaults.object(forKey: "panel.topAutoHide") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "panel.topAutoHide") }
    }

    /// Legacy preference retained for compatibility; presentation pinning no longer reads it.
    var panelAlwaysOnTop: Bool {
        get { defaults.object(forKey: Key.panelAlwaysOnTop) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.panelAlwaysOnTop) }
    }

    var revealPosition: RevealPosition {
        get {
            let position = RevealPosition(rawValue: defaults.integer(forKey: "panel.revealPosition")) ?? .top
            return position == .center ? .top : position
        }
        set { defaults.set((newValue == .center ? RevealPosition.top : newValue).rawValue, forKey: "panel.revealPosition") }
    }

    var panelDisplayMode: PanelDisplayMode {
        get { PanelDisplayMode(rawValue: defaults.integer(forKey: "panel.displayMode")) ?? .edge }
        set { defaults.set(newValue.rawValue, forKey: "panel.displayMode") }
    }

    var fixedPosition: RevealPosition {
        get {
            guard let raw = defaults.object(forKey: "panel.fixedPosition") as? Int else { return .center }
            return RevealPosition(rawValue: raw) ?? .center
        }
        set { defaults.set(newValue.rawValue, forKey: "panel.fixedPosition") }
    }

    var edgeRevealActive: Bool {
        panelDisplayMode == .edge && topRevealEnabled
    }

    var topRevealWidth: Double {
        get { defaults.object(forKey: "panel.topRevealWidth") as? Double ?? 240 }
        set { defaults.set(newValue, forKey: "panel.topRevealWidth") }
    }

    var topHideDelay: Double {
        get { panelDelay(forKey: Key.topHideDelay, fallback: 0.30) }
        set { defaults.set(Self.normalizedPanelDelay(newValue, fallback: 0.30), forKey: Key.topHideDelay) }
    }

    /// 鼠标进入顶部区域后，持续停留多久才展开
    var topRevealDelay: Double {
        get { panelDelay(forKey: Key.topRevealDelay, fallback: 0.18) }
        set { defaults.set(Self.normalizedPanelDelay(newValue, fallback: 0.18), forKey: Key.topRevealDelay) }
    }

    private func panelDelay(forKey key: String, fallback: Double) -> Double {
        guard let value = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(value) != CFBooleanGetTypeID() else { return fallback }
        return Self.normalizedPanelDelay(value.doubleValue, fallback: fallback)
    }

    private static func normalizedPanelDelay(_ value: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, minimumPanelDelay), maximumPanelDelay)
    }

    /// 其他 App 全屏时使用更长的触发延迟
    var fullscreenRevealGuard: Bool {
        get { defaults.object(forKey: Key.fullscreenRevealGuard) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.fullscreenRevealGuard) }
    }

    /// 新安装默认边缘唤起；保留旧版本明确保存的开关值。
    var topRevealEnabled: Bool {
        get { defaults.object(forKey: Key.topReveal) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.topReveal) }
    }
}
