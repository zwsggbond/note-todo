#pragma once
#include <array>
#include <string>

// Virtual key and modifier values follow RegisterHotKey. The matching table
// also drives the recorder, registry defaults, overlay hints and pin menus.
namespace capture_keys {
enum Context : unsigned { Selecting = 1, Selected = 2, Scrolling = 4, Review = 8, Pinned = 16 };
constexpr unsigned overlay = Selecting | Selected, output = Selected | Review | Pinned;
constexpr unsigned all = overlay | Scrolling | Review | Pinned;
enum Slot {
    Quick, Screenshot, TextCapture, WindowCapture, FullCapture, LongCapture, PinCapture, ClipboardOCR, FileOCR, PinClipboard,
    Area, Window, Toggle, Full, FullAlt, Scroll, Text, Pin, Save, Copy, CopyAlt, Close, CloseAlt,
    Pause, Undo, Finish, ZoomIn, Plus, ZoomOut, Fit, Edit, Redo, Pencil, Marker, Mosaic, Count
};
struct Binding {
    unsigned key = 0;
    unsigned modifiers = MOD_CONTROL | MOD_ALT;
    bool enabled = false;
    constexpr bool valid() const { return key >= 8 && key <= 254 && modifiers <= 15; }
    static constexpr unsigned combination(unsigned code, unsigned mods) {
        // Keypad Enter already arrives as VK_RETURN. Normalize the other
        // keypad equivalents for both dispatch and conflict detection.
        if (code == VK_ADD) { code = VK_OEM_PLUS; mods |= MOD_SHIFT; }
        if (code == VK_SUBTRACT) code = VK_OEM_MINUS;
        if (code == VK_NUMPAD0) code = '0';
        return (mods << 8) | code;
    }
    constexpr bool matches(unsigned code, unsigned mods) const {
        return enabled && combination(code, mods) == combination(key, modifiers);
    }
};
struct Definition {
    const wchar_t *name, *label;
    Binding preset;
    unsigned contexts = all;
};
inline constexpr Definition definitions[] = {
    {L"Shortcut", L"快捷剪贴板", {'V'}},
    {L"Screenshot", L"区域截图", {'S'}},
    {L"TextCapture", L"截图提取文字", {'T'}},
    {L"WindowCapture", L"窗口截图", {'W'}},
    {L"FullCapture", L"全屏截图", {'F'}},
    {L"LongCapture", L"框选后开始长截图", {'L'}},
    {L"PinCapture", L"框选后贴图", {'P'}},
    {L"ClipboardOCR", L"识别当前剪贴板图片", {'I'}},
    {L"FileOCR", L"识别图片文件", {'O'}},
    {L"PinClipboard", L"剪贴板贴图", {'B'}},
    {L"ShotArea", L"框选", {'A', 0, true}, overlay},
    {L"ShotWindow", L"选窗口", {'W', 0, true}, overlay},
    {L"ShotToggle", L"切换框选与窗口", {VK_SPACE, 0, true}, overlay},
    {L"ShotFull", L"全屏", {'F', 0, true}, overlay},
    {L"ShotFullAlt", L"全屏（副键）", {'A', MOD_CONTROL, true}, overlay},
    {L"ShotScroll", L"长截图", {'L', 0, true}, overlay},
    {L"ShotText", L"提取文字", {'T', 0, true}, Selecting | output},
    {L"ShotPin", L"贴图", {'P', 0, true}, overlay | Review},
    {L"ShotSave", L"保存", {'S', MOD_CONTROL, true}, output},
    {L"ShotCopy", L"复制", {'C', MOD_CONTROL, true}, output},
    {L"ShotCopyAlt", L"复制（副键）", {VK_RETURN, 0, true}, output},
    {L"ShotClose", L"关闭", {VK_ESCAPE, 0, true}},
    {L"ShotCloseAlt", L"关闭（副键）", {'W', MOD_CONTROL, true}},
    {L"ShotPause", L"暂停或继续", {VK_SPACE, 0, true}, Scrolling},
    {L"ShotUndo", L"撤回拼接或标注", {'Z', MOD_CONTROL, true}, Scrolling},
    {L"ShotFinish", L"完成长截图", {VK_RETURN, 0, true}, Scrolling},
    {L"ShotZoomIn", L"放大", {VK_OEM_PLUS, 0, true}, Review | Pinned},
    {L"ShotPlus", L"放大（副键）", {VK_OEM_PLUS, MOD_SHIFT, true}, Review | Pinned},
    {L"ShotZoomOut", L"缩小", {VK_OEM_MINUS, 0, true}, Review | Pinned},
    {L"ShotFit", L"适应窗口", {'0', 0, true}, Review | Pinned},
    {L"ShotEdit", L"标注 / 应用贴图", {VK_SPACE, 0, true}, Review | Pinned},
    {L"ShotRedo", L"重做标注", {'Z', MOD_CONTROL | MOD_SHIFT, true}, Review},
    {L"ShotPencil", L"画笔", {'B', 0, true}, Review},
    {L"ShotMarker", L"荧光笔", {'H', 0, true}, Review},
    {L"ShotMosaic", L"马赛克", {'M', 0, true}, Review},
};
static_assert(std::size(definitions) == Count);
constexpr int primary(int slot) {
    return slot == FullAlt ? Full : slot == CopyAlt ? Copy : slot == CloseAlt ? Close :
           slot == Plus ? ZoomIn : slot;
}
struct Bindings {
    std::array<Binding, Count> values{};
    constexpr Bindings() {
        for (int i = 0; i < Count; ++i) values[i] = definitions[i].preset;
    }
    int conflict(int slot, Binding candidate) const {
        if (!candidate.enabled) return Count;
        for (int i = 0; i < Count; ++i) {
            if (i == slot || !(definitions[i].contexts & definitions[slot].contexts)) continue;
            // A bare global key can also be a local action in a focused capture window.
            if ((i < Area) != (slot < Area) && !(i < Area ? values[i] : candidate).modifiers) continue;
            if (values[i].matches(candidate.key, candidate.modifiers)) return i;
        }
        return Count;
    }
    int action(unsigned context, unsigned code, unsigned mods) const {
        for (int i = Area; i < Count; ++i)
            if ((definitions[i].contexts & context) && values[i].matches(code, mods)) return primary(i);
        // Retain existing preview shortcuts when a profile reused the scroll undo key.
        if (context == Review && values[Undo].matches(code, mods)) return Undo;
        return Count;
    }
};
} // namespace capture_keys
