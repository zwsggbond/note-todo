#pragma once
#include <algorithm>
#include <cwctype>
#include <optional>
#include <string>

namespace panel_delay {
// Parse decimal seconds without locale, floating point, or overflow. More than
// two fractional digits and non-decimal forms are invalid, even beyond bounds.
inline std::optional<int> parse(const std::wstring &text) {
    size_t first = 0, last = text.size();
    while (first < last && std::iswspace(text[first])) ++first;
    while (last > first && std::iswspace(text[last - 1])) --last;
    bool negative = first < last && text[first] == L'-';
    if (first < last && (negative || text[first] == L'+')) ++first;
    int whole = 0, fraction = 0, digits = 0;
    bool point = false, anyDigit = false;
    for (size_t i = first; i < last; ++i) {
        wchar_t c = text[i];
        if (c == L'.' && !point) { point = true; continue; }
        if (c < L'0' || c > L'9') return std::nullopt;
        anyDigit = true;
        if (point) {
            if (++digits > 2) return std::nullopt;
            fraction = fraction * 10 + (c - L'0');
        } else {
            whole = std::min(10, whole * 10 + (c - L'0'));
        }
    }
    if (!anyDigit) return std::nullopt;
    if (digits == 1) fraction *= 10;
    return negative ? 0 : std::min(10000, whole * 1000 + fraction * 10);
}
inline std::wstring format(int value) {
    int hundredths = (std::clamp(value, 0, 10000) + 5) / 10;
    return std::to_wstring(hundredths / 100) + L"." +
           (hundredths % 100 < 10 ? L"0" : L"") + std::to_wstring(hundredths % 100);
}
inline int step(int value, int delta) {
    return static_cast<int>(std::clamp(static_cast<long long>(value) +
                                      static_cast<long long>(delta) * 50, 0LL, 10000LL));
}
}
