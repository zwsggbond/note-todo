#pragma once
#include "native_ui.h"
#include "capture_keys.h"
namespace capture_keys {
inline UINT modifiers() {
    UINT result = 0;
    if (GetKeyState(VK_CONTROL) < 0) result |= MOD_CONTROL;
    if (GetKeyState(VK_MENU) < 0) result |= MOD_ALT;
    if (GetKeyState(VK_SHIFT) < 0) result |= MOD_SHIFT;
    if (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0) result |= MOD_WIN;
    return result;
}
inline std::wstring shortcutName(UINT key, UINT mods) {
    if (key == VK_OEM_PLUS && mods == MOD_SHIFT) return L"+ (Shift+=)";
    std::wstring s;
    if (mods & MOD_CONTROL)
        s += L"Ctrl+";
    if (mods & MOD_ALT)
        s += L"Alt+";
    if (mods & MOD_SHIFT)
        s += L"Shift+";
    if (mods & MOD_WIN)
        s += L"Win+";
    if (key == VK_ESCAPE) return s + L"Esc";
    if (key == VK_RETURN) return s + L"Enter";
    if (key == VK_SPACE) return s + L"空格";
    if (key == VK_OEM_PLUS) return s + L"=";
    if (key == VK_OEM_MINUS) return s + L"-";
    wchar_t name[64]{};
    LONG scan = static_cast<LONG>(MapVirtualKeyW(key, MAPVK_VK_TO_VSC) << 16);
    if (key >= VK_PRIOR && key <= VK_DOWN)
        scan |= 1 << 24;
    GetKeyNameTextW(scan, name, 64);
    return s + (name[0] ? std::wstring(name) : std::to_wstring(key));
}
inline std::wstring names(const Bindings &keys, int slot) {
    std::wstring result;
    for (int i = Area; i < Count; ++i) {
        const auto &binding = keys.values[i];
        if (primary(i) != slot || !binding.enabled) continue;
        if (!result.empty()) result += L" / ";
        result += shortcutName(binding.key, binding.modifiers);
    }
    return result;
}
inline std::wstring hint(const Bindings &keys, int slot) {
    const auto text = names(keys, slot);
    return text.empty() ? L"" : L" · " + text + L" " + definitions[slot].label;
}
} // namespace capture_keys
