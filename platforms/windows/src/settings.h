#pragma once
#include "native_ui.h"
#include "capture_keys.h"
#include "reveal_geometry.h"
struct Settings {
    int width = visual::panelWidth, height = visual::panelHeight, theme = 0, limit = 1000, interval = 500,
        revealPosition = 0, fixedPosition = 8, revealWidth = 240, revealDelay = 180, hideDelay = 300;
    reveal::DisplayMode displayMode = reveal::DisplayMode::Edge;
    bool clipboard = false, paused = false, topReveal = true, autoHide = true, fullscreenGuard = true,
         shortcut = false, launch = false, alwaysOnTop = false;
    UINT key = 'V', modifiers = MOD_CONTROL | MOD_ALT;
    using Shortcut = capture_keys::Binding;
    capture_keys::Bindings bindings;
    Shortcut shortcutFor(int slot) const {
        return slot == capture_keys::Quick ? Shortcut{key, modifiers, shortcut} : bindings.values[slot];
    }
    int conflict(int slot, Shortcut candidate) const {
        auto current = bindings;
        current.values[capture_keys::Quick] = {key, modifiers, shortcut && clipboard};
        return current.conflict(slot, candidate);
    }
    static constexpr const wchar_t *path = L"Software\\ClipboardNotes";
    static DWORD get(const wchar_t *name, DWORD fallback) {
        DWORD n = fallback, size = sizeof(n);
        RegGetValueW(HKEY_CURRENT_USER, path, name, RRF_RT_REG_DWORD, nullptr, &n, &size);
        return n;
    }
    static bool put(const wchar_t *name, DWORD n) {
        return RegSetKeyValueW(HKEY_CURRENT_USER, path, name, REG_DWORD, &n, sizeof(n)) == ERROR_SUCCESS;
    }
    bool updateChecks = true;
    bool fixedDisplay() const { return displayMode == reveal::DisplayMode::Fixed; }
    bool edgeRevealActive() const { return reveal::edgeActive(displayMode, topReveal); }
    void load() {
        updateChecks = get(L"UpdateChecks", 1) != 0;
        width = std::clamp<int>(get(L"PanelWidth", 404), 320, 600);
        height = std::clamp<int>(get(L"PanelHeight", 600), 200, 900);
        theme = std::clamp<int>(get(L"Theme", 0), 0, 5);
        limit = std::clamp<int>(get(L"HistoryLimit", 1000), 50, 5000);
        interval = std::clamp<int>(get(L"Interval", 500), 300, 2000);
        revealPosition = reveal::edgePosition(get(L"RevealPosition", 0));
        fixedPosition = reveal::fixedPosition(get(L"FixedPosition", 8));
        displayMode = reveal::displayMode(get(L"DisplayMode", 0));
        revealWidth = std::clamp<int>(get(L"RevealWidth", 240), 160, 480);
        revealDelay = static_cast<int>(std::clamp<DWORD>(get(L"RevealDelay", 180), 0, 10000));
        hideDelay = static_cast<int>(std::clamp<DWORD>(get(L"HideDelay", 300), 0, 10000));
        // Legacy key retained; temporary panel pinning does not read this preference.
        alwaysOnTop = get(L"AlwaysOnTop", 0) != 0;
        clipboard = get(L"Clipboard", 0) != 0;
        paused = get(L"Paused", 0) != 0;
        topReveal = get(L"TopReveal", 1) != 0;
        autoHide = get(L"AutoHide", 1) != 0;
        fullscreenGuard = get(L"FullscreenGuard", 1) != 0;
        shortcut = get(L"Shortcut", 0) != 0;
        launch = get(L"Launch", 0) != 0;
        key = get(L"Key", 'V');
        modifiers = get(L"Modifiers", MOD_CONTROL | MOD_ALT) & (MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_WIN);
        if (key < 8 || key > 254) {
            key = 'V';
            modifiers = MOD_CONTROL | MOD_ALT;
        }
        // Load legacy Screenshot/TextCapture names first. Existing global
        // registrations take priority over newly introduced local defaults.
        bindings = {};
        for (int i = capture_keys::Screenshot; i < capture_keys::Count; ++i) {
            const auto &def = capture_keys::definitions[i];
            std::wstring name(def.name);
            Shortcut candidate{get((name + L"Key").c_str(), def.preset.key),
                get((name + L"Modifiers").c_str(), def.preset.modifiers),
                get(name.c_str(), def.preset.enabled) != 0};
            if (!candidate.valid()) candidate = def.preset;
            bindings.values[i] = candidate;
        }
        for (int i = capture_keys::Area; i < capture_keys::Count; ++i) {
            auto &binding = bindings.values[i];
            if (conflict(i, binding) < i) binding.enabled = false;
        }
    }
    bool save() const {
        bool ok = true;
        auto set = [&](const wchar_t *n, DWORD v) { ok = put(n, v) && ok; };
        set(L"PanelWidth", width);
        set(L"PanelHeight", height);
        set(L"Theme", theme);
        set(L"HistoryLimit", limit);
        set(L"Interval", interval);
        set(L"RevealPosition", revealPosition);
        set(L"FixedPosition", fixedPosition);
        set(L"DisplayMode", static_cast<DWORD>(displayMode));
        set(L"RevealWidth", revealWidth);
        set(L"RevealDelay", std::clamp(revealDelay, 0, 10000));
        set(L"HideDelay", std::clamp(hideDelay, 0, 10000));
        set(L"AlwaysOnTop", alwaysOnTop);
        set(L"Clipboard", clipboard);
        set(L"Paused", paused);
        set(L"TopReveal", topReveal);
        set(L"AutoHide", autoHide);
        set(L"FullscreenGuard", fullscreenGuard);
        set(L"Shortcut", shortcut);
        auto saveShortcut = [&](const wchar_t *prefix, Shortcut binding) {
            const std::wstring name(prefix);
            set(name.c_str(), binding.enabled);
            set((name + L"Key").c_str(), binding.key);
            set((name + L"Modifiers").c_str(), binding.modifiers);
        };
        for (int i = capture_keys::Screenshot; i < capture_keys::Count; ++i)
            saveShortcut(capture_keys::definitions[i].name, bindings.values[i]);
        set(L"Key", key);
        set(L"Modifiers", modifiers);
        set(L"Launch", launch);
        set(L"UpdateChecks", updateChecks);
        return ok;
    }
    static bool launchAtLogin(bool enabled) {
        constexpr auto run = L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
        if (!enabled) {
            HKEY keyHandle = nullptr;
            auto result = RegOpenKeyExW(HKEY_CURRENT_USER, run, 0, KEY_SET_VALUE, &keyHandle);
            if (result == ERROR_FILE_NOT_FOUND)
                return true;
            if (result != ERROR_SUCCESS)
                return false;
            result = RegDeleteValueW(keyHandle, L"ClipboardNotes");
            RegCloseKey(keyHandle);
            return result == ERROR_SUCCESS || result == ERROR_FILE_NOT_FOUND;
        }
        std::vector<wchar_t> pathBuffer(32768);
        DWORD n = GetModuleFileNameW(nullptr, pathBuffer.data(), static_cast<DWORD>(pathBuffer.size()));
        if (!n || n >= pathBuffer.size())
            return false;
        auto value = L"\"" + std::wstring(pathBuffer.data(), n) + L"\"";
        return RegSetKeyValueW(HKEY_CURRENT_USER, run, L"ClipboardNotes", REG_SZ, value.c_str(),
                               static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t))) == ERROR_SUCCESS;
    }
};
