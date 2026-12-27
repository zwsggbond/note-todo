//
//  ClipboardHotKey.swift
//  ClipboardNotes
//
//  使用 Carbon 注册全局快捷键，无需键盘监听权限。
//

import AppKit
import Carbon

struct ClipboardShortcut: Codable, Equatable, Sendable {
    var enabled: Bool
    var keyCode: UInt32
    var modifiers: UInt32

    static let defaultValue = ClipboardShortcut(
        enabled: false,
        keyCode: UInt32(kVK_ANSI_V),
        modifiers: UInt32(controlKey | optionKey)
    )

    static let supportedModifiers = UInt32(cmdKey | controlKey | optionKey | shiftKey)

    /// NSEvent 的硬件键码直接保存，不按字符或预设组合限制。
    init(enabled: Bool, keyCode: UInt32, modifiers: UInt32) {
        self.enabled = enabled
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(event: NSEvent, enabled: Bool) {
        guard event.type == .keyDown else { return nil }
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        self.init(enabled: enabled, keyCode: UInt32(event.keyCode), modifiers: modifiers)
        guard isValid else { return nil }
    }

    var displayName: String {
        guard isValid else { return "无效快捷键" }
        var symbols = ""
        if modifiers & UInt32(controlKey) != 0 { symbols += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { symbols += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { symbols += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { symbols += "⌘" }
        return symbols + keyLabel
    }

    var isValid: Bool {
        keyCode <= UInt32(UInt16.max) &&
        !Self.modifierKeyCodes.contains(Int(keyCode)) &&
        modifiers & ~Self.supportedModifiers == 0
    }

    private static let modifierKeyCodes: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift,
        kVK_Option, kVK_RightOption, kVK_Control, kVK_RightControl,
        kVK_CapsLock, kVK_Function
    ]

    // 这里只提供标签，并非可录制按键白名单。
    private static let specialKeyLabels: [Int: String] = [
        kVK_Return: "Return", kVK_Tab: "Tab", kVK_Space: "Space",
        kVK_Delete: "Delete", kVK_ForwardDelete: "Forward Delete", kVK_Escape: "Esc",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
        kVK_Help: "Help", kVK_ANSI_KeypadClear: "Keypad Clear",
        kVK_ANSI_KeypadEnter: "Keypad Enter", kVK_ANSI_KeypadDecimal: "Keypad .",
        kVK_ANSI_KeypadMultiply: "Keypad ×", kVK_ANSI_KeypadPlus: "Keypad +",
        kVK_ANSI_KeypadDivide: "Keypad /", kVK_ANSI_KeypadMinus: "Keypad −",
        kVK_ANSI_KeypadEquals: "Keypad =", kVK_ANSI_Keypad0: "Keypad 0",
        kVK_ANSI_Keypad1: "Keypad 1", kVK_ANSI_Keypad2: "Keypad 2",
        kVK_ANSI_Keypad3: "Keypad 3", kVK_ANSI_Keypad4: "Keypad 4",
        kVK_ANSI_Keypad5: "Keypad 5", kVK_ANSI_Keypad6: "Keypad 6",
        kVK_ANSI_Keypad7: "Keypad 7", kVK_ANSI_Keypad8: "Keypad 8",
        kVK_ANSI_Keypad9: "Keypad 9", kVK_JIS_KeypadComma: "Keypad ,",
        kVK_JIS_Eisu: "英数", kVK_JIS_Kana: "かな",
        kVK_VolumeUp: "Volume Up", kVK_VolumeDown: "Volume Down", kVK_Mute: "Mute",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20"
    ]

    private var keyLabel: String {
        if let label = Self.specialKeyLabels[Int(keyCode)] { return label }
        // 输入法可能没有布局数据，此时使用当前键盘布局，而不是假定 ANSI/US。
        let source = TISCopyCurrentKeyboardLayoutInputSource().takeRetainedValue()
        if let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
            let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
            let layout = UnsafeRawPointer(CFDataGetBytePtr(data)).assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 16)
            // 标签显示布局中的基础键；修饰键单独显示，避免 Option 产生的字符歧义。
            let status = UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState, characters.count, &length, &characters
            )
            if status == noErr, length > 0 {
                let label = String(utf16CodeUnits: characters, count: length)
                if !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                    return label.uppercased()
                }
            }
        }
        return "Key \(keyCode)"
    }
}

@MainActor
final class ClipboardHotKey {
    static let shared = ClipboardHotKey(signature: 0x434C504E)
    static let capture = ClipboardHotKey(signature: 0x43415054)
    static let text = ClipboardHotKey(signature: 0x54455854)
    private static let registered = Dictionary(uniqueKeysWithValues: CaptureCommand.allCases.enumerated().map { index, command in
        let key = switch command {
        case .area: capture
        case .text: text
        default: ClipboardHotKey(signature: 0x53435430 + UInt32(index))
        }
        return (command, key)
    })
    static func controller(for command: CaptureCommand) -> ClipboardHotKey { registered[command]! }
    static let actions = [shared] + CaptureCommand.allCases.map { controller(for: $0) }

    static func pauseForRecording() -> Bool {
        guard !actions.contains(where: { $0.isRecording }) else { return false }
        for action in actions where !action.beginRecording() {
            resumeAfterRecording()
            return false
        }
        return true
    }

    static func resumeAfterRecording() {
        for action in actions { action.endRecording() }
    }

    var onActivate: (() -> Void)?
    private(set) var activeShortcut: ClipboardShortcut?
    private(set) var errorMessage: String?
    /// AppDelegate 如有额外的激活入口，可用此状态忽略录制期间的激活。
    private(set) var isRecording = false
    private var suspendedShortcut: ClipboardShortcut?
    private var suspendedError: String?

    private let signature: OSType
    private static var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var activeID: UInt32?
    private var nextID: UInt32 = 1

    private init(signature: OSType) { self.signature = signature }

    /// 成功后调用方必须配对调用 endRecording（包括取消、隐藏和失焦）。
    @discardableResult
    func beginRecording() -> Bool {
        guard !isRecording else { return false }
        if let hotKey {
            let status = UnregisterEventHotKey(hotKey)
            guard status == noErr else {
                errorMessage = "无法暂停原快捷键，未开始录制（错误码：\(status)）。"
                return false
            }
        }
        suspendedShortcut = activeShortcut
        suspendedError = errorMessage
        hotKey = nil
        activeID = nil
        activeShortcut = nil
        isRecording = true
        return true
    }

    @discardableResult
    func endRecording() -> Bool {
        guard isRecording else { return true }
        let previous = suspendedShortcut
        let previousError = suspendedError
        suspendedShortcut = nil
        suspendedError = nil
        isRecording = false
        if let previous, !apply(previous) {
            errorMessage = "恢复原快捷键失败，设置未改变，请重新应用。\(errorMessage ?? "")"
            return false
        }
        errorMessage = previousError
        return true
    }

    @discardableResult
    func apply(_ shortcut: ClipboardShortcut, checkCaptureKeys: Bool = false) -> Bool {
        // Unmodified keys are routed to the focused capture panel first.
        if checkCaptureKeys, shortcut.enabled, shortcut.modifiers != 0, activeShortcut != shortcut,
           let action = CaptureKeyMap.shared.conflict(shortcut) {
            errorMessage = "与截图操作「\(action.title)」冲突，请先更换或关闭该操作键。"
            return false
        }
        guard !isRecording else {
            errorMessage = "请先结束快捷键录制，再应用设置。"
            return false
        }
        guard shortcut.isValid else {
            errorMessage = "快捷键无效，请按一个非修饰键，可搭配 Command、Control、Option、Shift。"
            return false
        }

        if !shortcut.enabled {
            if let hotKey {
                let status = UnregisterEventHotKey(hotKey)
                guard status == noErr else {
                    errorMessage = "无法停用快捷键（错误码：\(status)）。"
                    return false
                }
            }
            hotKey = nil
            activeID = nil
            activeShortcut = nil
            errorMessage = nil
            return true
        }

        if hotKey != nil, activeShortcut == shortcut {
            errorMessage = nil
            return true
        }

        guard installHandlerIfNeeded() else { return false }

        let candidateID = nextID
        nextID = nextID == UInt32.max ? 1 : nextID + 1
        if Self.actions.contains(where: { $0 !== self && $0.activeShortcut == shortcut }) {
            errorMessage = "这个组合已用于其他操作，请更换快捷键。"
            return false
        }
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode, shortcut.modifiers,
            EventHotKeyID(signature: signature, id: candidateID),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &candidate
        )
        guard status == noErr, let candidate else {
            if status == OSStatus(eventHotKeyExistsErr) {
                errorMessage = "快捷键 \(shortcut.displayName) 已被占用，请选择其他组合。"
            } else {
                errorMessage = "无法注册快捷键 \(shortcut.displayName)，可能被系统保留或占用（错误码：\(status)）。原设置未改变。"
            }
            return false
        }

        // 先注册候选键，注册冲突时不影响原有快捷键。
        if let hotKey {
            let removalStatus = UnregisterEventHotKey(hotKey)
            guard removalStatus == noErr else {
                UnregisterEventHotKey(candidate)
                errorMessage = "无法替换原快捷键（错误码：\(removalStatus)）。"
                return false
            }
        }
        hotKey = candidate
        activeID = candidateID
        activeShortcut = shortcut
        errorMessage = nil
        return true
    }

    func stop() {
        isRecording = false
        suspendedShortcut = nil
        suspendedError = nil
        errorMessage = nil
        if let hotKey {
            let status = UnregisterEventHotKey(hotKey)
            if status != noErr {
                errorMessage = "无法注销快捷键（错误码：\(status)）。"
            }
        }
        hotKey = nil
        activeID = nil
        activeShortcut = nil
        if let handler = Self.handler, !Self.actions.contains(where: { $0.hotKey != nil }) {
            let status = RemoveEventHandler(handler)
            if status != noErr {
                errorMessage = "无法移除快捷键事件处理器（错误码：\(status)）。"
            }
            Self.handler = nil
        }
    }

    private func installHandlerIfNeeded() -> Bool {
        guard Self.handler == nil else { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                // Carbon 应用事件处理器由主线程事件循环同步调用。
                return MainActor.assumeIsolated {
                    for action in ClipboardHotKey.actions where action.handleEvent(event) == noErr {
                        return noErr
                    }
                    return OSStatus(eventNotHandledErr)
                }
            },
            1, &eventType, nil, &Self.handler
        )
        guard status == noErr, Self.handler != nil else {
            errorMessage = "无法安装快捷键事件处理器（错误码：\(status)）。"
            return false
        }
        return true
    }

    private func handleEvent(_ event: EventRef) -> OSStatus {
        guard GetEventClass(event) == OSType(kEventClassKeyboard),
              GetEventKind(event) == UInt32(kEventHotKeyPressed) else {
            return OSStatus(eventNotHandledErr)
        }
        var identifier = EventHotKeyID()
        let status = GetEventParameter(
            event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &identifier
        )
        guard status == noErr,
              !isRecording,
              identifier.signature == signature,
              identifier.id == activeID,
              hotKey != nil else {
            return OSStatus(eventNotHandledErr)
        }
        onActivate?()
        return noErr
    }
}

enum CaptureCommand: String, CaseIterable {
    case area, text, window, screen, scroll, pin, pasteboard, file, pinClipboard

    var title: String {
        switch self {
        case .area: "区域截图"
        case .text: "截图提取文字"
        case .window: "窗口截图"
        case .screen: "全屏截图"
        case .scroll: "框选长截图"
        case .pin: "框选贴图"
        case .pasteboard: "识别剪贴板图片"
        case .file: "识别图片文件"
        case .pinClipboard: "剪贴板贴图"
        }
    }

    @MainActor var hotkey: ClipboardHotKey {
        ClipboardHotKey.controller(for: self)
    }

    var preset: ClipboardShortcut {
        let key: Int = switch self {
        case .area: kVK_ANSI_S
        case .text: kVK_ANSI_T
        case .window: kVK_ANSI_W
        case .screen: kVK_ANSI_F
        case .scroll: kVK_ANSI_L
        case .pin: kVK_ANSI_P
        case .pasteboard: kVK_ANSI_I
        case .file: kVK_ANSI_O
        case .pinClipboard: kVK_ANSI_B
        }
        return ClipboardShortcut(enabled: false, keyCode: UInt32(key), modifiers: UInt32(controlKey | optionKey))
    }
}
