// The shortcut resolver runs without a Windows desktop. Use Win32's public
// virtual-key values for a host-side test as well as the native build.
#ifdef _WIN32
#include <windows.h>
#else
constexpr unsigned MOD_ALT = 1, MOD_CONTROL = 2, MOD_SHIFT = 4;
constexpr unsigned VK_ADD = 107, VK_SUBTRACT = 109, VK_NUMPAD0 = 96;
constexpr unsigned VK_SPACE = 32, VK_ESCAPE = 27, VK_RETURN = 13, VK_OEM_PLUS = 187, VK_OEM_MINUS = 189;
#endif
#include "../src/capture_keys.h"
#include <cassert>
#include <iostream>

int main() {
    namespace k = capture_keys;
    k::Bindings keys;
    const std::string defaults = "STWFLPIOB";
    for (int i = k::Screenshot; i < k::Area; ++i) {
        const auto &binding = keys.values[i];
        assert(!binding.enabled && binding.modifiers == (MOD_CONTROL | MOD_ALT));
        assert(binding.key == unsigned(defaults.at(i - k::Screenshot)));
    }
    for (int i = k::Area; i < k::Count; ++i) {
        auto &binding = keys.values[i];
        assert(keys.conflict(i, binding) == k::Count);
        for (unsigned context : {k::Selecting, k::Selected, k::Scrolling, k::Review, k::Pinned}) {
            if (!(k::definitions[i].contexts & context)) continue;
            assert(keys.action(context, binding.key, binding.modifiers) == k::primary(i));
            binding.enabled = false;
            assert(keys.action(context, binding.key, binding.modifiers) == k::Count);
            binding.enabled = true;
        }
    }
    assert(keys.action(k::Selecting, VK_SPACE, 0) == k::Toggle);
    assert(keys.action(k::Scrolling, VK_SPACE, 0) == k::Pause);
    assert(keys.action(k::Selected, VK_RETURN, 0) == k::Copy);
    assert(keys.action(k::Scrolling, VK_RETURN, 0) == k::Finish);
    assert(keys.action(k::Scrolling, 'Z', MOD_CONTROL) == k::Undo);
    assert(keys.action(k::Review, 'Z', MOD_CONTROL) == k::Undo);
    auto legacy = keys;
    legacy.values[k::Undo] = legacy.values[k::ZoomIn];
    assert(legacy.action(k::Review, VK_OEM_PLUS, 0) == k::ZoomIn);
    assert(legacy.action(k::Scrolling, VK_OEM_PLUS, 0) == k::Undo);
    assert(keys.action(k::Pinned, 'W', MOD_CONTROL) == k::Close);
    assert(keys.action(k::Pinned, VK_SPACE, 0) == k::Edit);
    assert(keys.action(k::Review, 'Z', MOD_CONTROL | MOD_SHIFT) == k::Redo);
    assert(keys.action(k::Review, 'B', 0) == k::Pencil);
    assert(keys.action(k::Review, 'H', 0) == k::Marker);
    assert(keys.action(k::Review, 'M', 0) == k::Mosaic);
    assert(keys.action(k::Selected, 'W', MOD_ALT) == k::Count);
    assert(keys.action(k::Review, VK_OEM_PLUS, MOD_SHIFT) == k::ZoomIn);
    assert(keys.action(k::Pinned, VK_OEM_PLUS, 0) == k::ZoomIn);
    assert(keys.action(k::Pinned, VK_ADD, 0) == k::ZoomIn);
    assert(keys.action(k::Review, VK_SUBTRACT, 0) == k::ZoomOut);
    assert(keys.action(k::Review, VK_NUMPAD0, 0) == k::Fit);
    assert(keys.conflict(k::Copy, {VK_ADD, 0, true}) == k::Plus);
    keys.values[k::Plus].enabled = false;
    assert(keys.action(k::Pinned, VK_ADD, 0) == k::Count);
    for (int slot = k::Screenshot; slot < k::Area; ++slot) {
        k::Bindings single;
        single.values[slot] = {'P', 0, true};
        assert(single.values[slot].valid());
        assert(single.conflict(slot, single.values[slot]) == k::Count);
        assert(single.conflict(k::Pin, single.values[k::Pin]) == k::Count);
        assert(single.conflict(k::Quick, single.values[slot]) == slot);
        assert(single.action(k::Selected, 'P', 0) == k::Pin);
        assert(single.conflict(k::Text, single.values[slot]) == k::Pin);
    }
    keys.values[k::Quick].enabled = true;
    keys.values[k::Screenshot].enabled = true;
    assert(keys.conflict(k::Copy, {'V', MOD_CONTROL | MOD_ALT, true}) == k::Quick);
    assert(keys.conflict(k::Text, {'S', MOD_CONTROL | MOD_ALT, true}) == k::Screenshot);
    assert(keys.conflict(k::Screenshot, {'S', MOD_CONTROL, true}) == k::Save);
    assert(keys.conflict(k::Area, {'Z', MOD_CONTROL, true}) == k::Count);
    assert(keys.conflict(k::Pause, {'Z', MOD_CONTROL, true}) == k::Undo);
    keys.values[k::Pause] = {'K', MOD_SHIFT, true};
    assert(keys.action(k::Scrolling, VK_SPACE, 0) == k::Count);
    assert(keys.action(k::Scrolling, 'K', MOD_SHIFT) == k::Pause);
    std::cout << "9 global and " << k::Count - k::Area << " local bindings passed across 5 contexts\n";
}
