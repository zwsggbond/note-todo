import AppKit
import Carbon

/// A key may be reused where the two windows cannot handle it at the same time.
struct CaptureScope: OptionSet {
    let rawValue: Int
    static let selection = Self(rawValue: 1)
    static let preview = Self(rawValue: 2)
    static let pin = Self(rawValue: 4)
    static let scrolling = Self(rawValue: 8)
    static let all: Self = [.selection, .preview, .pin, .scrolling]
}

/// Keep the identifiers separate from localized labels and toolbar actions.
/// Secondary shortcuts can be turned off or rebound independently.
enum CaptureKey: String, CaseIterable {
    case area, window, switchMode, screen, selectAll
    case scroll, text, pin, save, copy, confirmCopy, close, closeWindow
    case pauseResume, undo, finish
    case zoomIn, plus, zoomOut, fit
    case annotate, redo, pencil, marker, mosaic

    private var definition: (title: String, key: Int, modifiers: Int, scope: CaptureScope) {
        switch self {
        case .area: ("切换框选", kVK_ANSI_A, 0, .selection)
        case .window: ("选择窗口", kVK_ANSI_W, 0, .selection)
        case .switchMode: ("切换框选 / 窗口", kVK_Space, 0, .selection)
        case .screen: ("全屏", kVK_ANSI_F, 0, .selection)
        case .selectAll: ("全屏 · 备用", kVK_ANSI_A, cmdKey, .selection)
        case .scroll: ("开始长截图", kVK_ANSI_L, 0, .selection)
        case .text: ("提取文字", kVK_ANSI_T, 0, [.selection, .preview, .pin])
        case .pin: ("贴到桌面", kVK_ANSI_P, 0, [.selection, .preview])
        case .save: ("保存 PNG", kVK_ANSI_S, cmdKey, [.selection, .preview, .pin])
        case .copy: ("复制图片", kVK_ANSI_C, cmdKey, [.selection, .preview, .pin])
        case .confirmCopy: ("复制 · 备用", kVK_Return, 0, [.selection, .preview, .pin])
        case .close: ("取消 / 关闭", kVK_Escape, 0, .all)
        case .closeWindow: ("关闭 · 备用", kVK_ANSI_W, cmdKey, .all)
        case .pauseResume: ("暂停 / 继续", kVK_Space, 0, .scrolling)
        case .undo: ("撤回拼接或标注", kVK_ANSI_Z, cmdKey, .scrolling)
        case .finish: ("完成长截图", kVK_Return, 0, .scrolling)
        case .zoomIn: ("放大", kVK_ANSI_Equal, 0, [.preview, .pin])
        case .plus: ("放大 · 备用", kVK_ANSI_Equal, shiftKey, [.preview, .pin])
        case .zoomOut: ("缩小", kVK_ANSI_Minus, 0, [.preview, .pin])
        case .fit: ("适应窗口", kVK_ANSI_0, 0, [.preview, .pin])
        case .annotate: ("标注 / 应用贴图", kVK_Space, 0, [.preview, .pin])
        case .redo: ("重做标注", kVK_ANSI_Z, cmdKey | shiftKey, .preview)
        case .pencil: ("画笔", kVK_ANSI_B, 0, .preview)
        case .marker: ("荧光笔", kVK_ANSI_H, 0, .preview)
        case .mosaic: ("马赛克", kVK_ANSI_M, 0, .preview)
        }
    }
    var title: String { definition.title }
    var scope: CaptureScope { definition.scope }
    var preset: ClipboardShortcut {
        let item = definition
        return ClipboardShortcut(enabled: true, keyCode: UInt32(item.key), modifiers: UInt32(item.modifiers))
    }
}

extension ClipboardShortcut {
    /// Treat the numeric keypad as an alias while the corresponding default
    /// key is retained. New bindings also participate in conflict checks.
    fileprivate var captureCombination: ClipboardShortcut {
        var key = self
        switch Int(keyCode) {
        case kVK_ANSI_KeypadEnter: key.keyCode = UInt32(kVK_Return)
        case kVK_ANSI_KeypadMinus: key.keyCode = UInt32(kVK_ANSI_Minus)
        case kVK_ANSI_Keypad0: key.keyCode = UInt32(kVK_ANSI_0)
        case kVK_ANSI_KeypadEquals: key.keyCode = UInt32(kVK_ANSI_Equal)
        case kVK_ANSI_KeypadPlus:
            key.keyCode = UInt32(kVK_ANSI_Equal)
            key.modifiers |= UInt32(shiftKey)
        default: break
        }
        return key
    }
}

@MainActor
final class CaptureKeyMap {
    static let shared = CaptureKeyMap(defaults: .standard, respecting: ClipboardHotKey.actions.compactMap(\.activeShortcut))
    static let changed = Notification.Name("note-todo.captureKeysChanged")
    private let defaults: UserDefaults
    private var values: [CaptureKey: ClipboardShortcut] = [:]
    private static func storageKey(_ key: CaptureKey) -> String { "capture.local." + key.rawValue }

    init(defaults: UserDefaults, respecting globals: [ClipboardShortcut] = []) {
        self.defaults = defaults
        for key in CaptureKey.allCases {
            if let data = defaults.data(forKey: Self.storageKey(key)),
               let saved = try? JSONDecoder().decode(ClipboardShortcut.self, from: data), saved.isValid {
                values[key] = saved
            }
            // Never steal an older global shortcut with a newly introduced default.
            // Suppress the colliding local key for this run only, leaving disk untouched.
            var binding = self[key]
            let olderLocal = CaptureKey.allCases.prefix(while: { $0 != key }).contains {
                !$0.scope.isDisjoint(with: key.scope) && self[$0].captureCombination == binding.captureCombination
            }
            if binding.enabled && (olderLocal || globals.contains(where: {
                $0.modifiers != 0 && $0.captureCombination == binding.captureCombination
            })) {
                binding.enabled = false
                values[key] = binding
            }
        }
    }

    subscript(_ key: CaptureKey) -> ClipboardShortcut { values[key] ?? key.preset }

    func conflict(_ shortcut: ClipboardShortcut, replacing key: CaptureKey? = nil) -> CaptureKey? {
        match(shortcut, scope: key?.scope ?? .all, excluding: key)
    }

    func match(_ shortcut: ClipboardShortcut, scope: CaptureScope, excluding key: CaptureKey? = nil) -> CaptureKey? {
        guard shortcut.enabled else { return nil }
        let target = shortcut.captureCombination
        if let match = CaptureKey.allCases.first(where: {
            $0 != key && !$0.scope.isDisjoint(with: scope) && self[$0].captureCombination == target
        }) { return match }
        // Older profiles may reuse the scroll undo key in previews. Keep the
        // preview binding authoritative without changing either saved shortcut.
        if scope == .preview && key == nil && self[.undo].captureCombination == target { return .undo }
        return nil
    }

    /// Validate before committing so a rejected recording never drops the old mapping.
    func save(_ shortcut: ClipboardShortcut, for key: CaptureKey) -> String? {
        guard shortcut.isValid, let data = try? JSONEncoder().encode(shortcut) else { return "快捷键无效，请重新录制。" }
        if shortcut.enabled {
            if let other = conflict(shortcut, replacing: key) {
                return "与「\(other.title)」冲突，请更换快捷键或先关闭该操作。"
            }
            if ClipboardHotKey.actions.contains(where: { hotkey in
                guard let active = hotkey.activeShortcut, active.modifiers != 0 else { return false }
                return active.captureCombination == shortcut.captureCombination
            }) {
                return "该组合已用于全局快捷键，请更换组合。"
            }
        }
        defaults.set(data, forKey: Self.storageKey(key))
        values[key] = shortcut
        NotificationCenter.default.post(name: Self.changed, object: self)
        return nil
    }

    func labels(_ keys: [CaptureKey]) -> String {
        keys.compactMap { key in
            let shortcut = self[key]
            return shortcut.enabled ? shortcut.displayName : nil
        }.joined(separator: " / ")
    }
}
