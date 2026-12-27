#pragma once
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include "theme.h"
#include <algorithm>
#include <cmath>
#include <commctrl.h>
#include <dwmapi.h>
#include <functional>
#include <objidl.h>
#include <gdiplus.h>
#include <map>
#include <memory>
#include <richedit.h>
#include <stdexcept>
#include <string>
#include <string_view>
#include <cstring>
#include <vector>
#include <windowsx.h>

namespace ui {
inline HINSTANCE instance;
inline int themeIndex = 0;
inline bool dark = false;
inline bool highContrast = false;
inline bool animationsEnabled = true;
inline visual::Palette contrastPalette{};
inline std::map<int, HFONT> fonts;
inline UINT nextID = 1000;
inline COLORREF rgb(uint32_t hex) { return RGB((hex >> 16) & 255, (hex >> 8) & 255, hex & 255); }
inline Gdiplus::Color color(uint32_t hex, BYTE alpha = 255) {
    return {alpha, static_cast<BYTE>(hex >> 16), static_cast<BYTE>(hex >> 8), static_cast<BYTE>(hex)};
}
inline uint32_t systemColor(int index) {
    const auto c = GetSysColor(index);
    return (GetRValue(c) << 16) | (GetGValue(c) << 8) | GetBValue(c);
}
inline const visual::Palette &palette() {
    return highContrast ? contrastPalette : visual::palettes[themeIndex * 2 + (dark ? 1 : 0)];
}
inline uint32_t textColor() { return highContrast ? systemColor(COLOR_WINDOWTEXT) : (dark ? 0xF5F3F7 : 0x242631); }
inline uint32_t secondary() { return highContrast ? textColor() : (dark ? 0xD1CCD7 : 0x555B68); }
inline uint32_t onAccent() { return highContrast ? systemColor(COLOR_HIGHLIGHTTEXT) : (dark ? 0x242631 : 0xFFFFFF); }
inline uint32_t dangerColor() { return highContrast ? textColor() : (dark ? 0xFFADB4 : 0xAC2943); }
inline int px(HWND w, int value) { return MulDiv(value, GetDpiForWindow(w), 96); }
inline void detectAppearance() {
    DWORD value = 1, size = sizeof(value);
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                 L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &value, &size);
    HIGHCONTRASTW contrast{};
    contrast.cbSize = sizeof(contrast);
    SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
    dark = value == 0;
    highContrast = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
    const auto surface = systemColor(COLOR_WINDOW), ink = systemColor(COLOR_WINDOWTEXT);
    const auto accent = systemColor(COLOR_HIGHLIGHT);
    contrastPalette = {accent, accent, surface, surface, ink, ink, accent, surface};
    BOOL animate = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animate, 0);
    animationsEnabled = animate && !highContrast;
}
inline std::wstring wide(const std::string &text) {
    if (text.empty())
        return {};
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
                                    nullptr, 0);
    if (!count)
        throw std::runtime_error("Invalid UTF-8");
    std::wstring result(count, 0);
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
                        result.data(), count);
    return result;
}
inline std::string utf8(const std::wstring &text) {
    if (text.empty())
        return {};
    int count = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
                                    nullptr, 0, nullptr, nullptr);
    if (!count)
        throw std::runtime_error("Invalid UTF-16");
    std::string result(count, 0);
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
                        result.data(), count, nullptr, nullptr);
    return result;
}
inline std::wstring text(HWND w) {
    std::wstring value(GetWindowTextLengthW(w) + 1, 0);
    value.resize(GetWindowTextW(w, value.data(), static_cast<int>(value.size())));
    return value;
}
inline HFONT font(HWND w, int size = 13, bool bold = false) {
    int height = px(w, size), key = height * 2 + (bold ? 1 : 0);
    auto found = fonts.find(key);
    if (found != fonts.end())
        return found->second;
    return fonts[key] = CreateFontW(-height, 0, 0, 0, bold ? FW_SEMIBOLD : FW_NORMAL, FALSE, FALSE, FALSE,
                                    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                                    CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
}
inline void move(HWND w, int x, int y, int width, int height) {
    HWND parent = GetParent(w);
    MoveWindow(w, px(parent, x), px(parent, y), std::max(1, px(parent, width)),
               std::max(1, px(parent, height)), TRUE);
    SendMessageW(w, WM_SETFONT, reinterpret_cast<WPARAM>(font(parent)), TRUE);
}
inline HWND control(HWND parent, const wchar_t *type, const wchar_t *title, DWORD style = 0, DWORD ex = 0) {
    HWND result =
        CreateWindowExW(ex, type, title, WS_CHILD | WS_VISIBLE | style, 0, 0, 1, 1, parent,
                        reinterpret_cast<HMENU>(static_cast<UINT_PTR>(nextID++)), instance, nullptr);
    if (!result)
        throw std::runtime_error("Cannot create native control");
    SendMessageW(result, WM_SETFONT, reinterpret_cast<WPARAM>(font(parent)), TRUE);
    return result;
}
inline void round(Gdiplus::Graphics &g, Gdiplus::RectF r, float radius, uint32_t fill, uint32_t border = 0,
                  float stroke = 0, bool fillInterior = true) {
    Gdiplus::GraphicsPath path;
    radius = std::min(radius, std::min(r.Width, r.Height) / 2);
    float d = radius * 2;
    path.AddArc(r.X, r.Y, d, d, 180, 90);
    path.AddArc(r.GetRight() - d, r.Y, d, d, 270, 90);
    path.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0, 90);
    path.AddArc(r.X, r.GetBottom() - d, d, d, 90, 90);
    path.CloseFigure();
    Gdiplus::SolidBrush brush(color(fill));
    if (fillInterior) g.FillPath(&brush, &path);
    if (stroke > 0) {
        Gdiplus::Pen pen(color(border), stroke);
        g.DrawPath(&pen, &path);
    }
}
inline void label(HDC dc, HWND w, const std::wstring &value, RECT r, int size = 13, uint32_t tint = UINT32_MAX,
                  UINT flags = DT_LEFT | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS, bool bold = false) {
    HGDIOBJ old = SelectObject(dc, font(w, size, bold));
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, rgb(tint == UINT32_MAX ? textColor() : tint));
    DrawTextW(dc, value.c_str(), static_cast<int>(value.size()), &r, flags | DT_NOPREFIX);
    SelectObject(dc, old);
}
inline RECT rect(HWND w, int x, int y, int width, int height) {
    return {px(w, x), px(w, y), px(w, x + width), px(w, y + height)};
}
struct Paint {
    HWND window;
    PAINTSTRUCT ps{};
    HDC target, dc;
    HBITMAP bitmap = nullptr;
    HGDIOBJ previous = nullptr;
    RECT bounds{};
    explicit Paint(HWND w, bool buffered = true) : window(w) {
        target = BeginPaint(w, &ps);
        GetClientRect(w, &bounds);
        if (!buffered) {
            dc = target;
            return;
        }
        dc = CreateCompatibleDC(target);
        bitmap = CreateCompatibleBitmap(target, std::max(1L, bounds.right), std::max(1L, bounds.bottom));
        previous = SelectObject(dc, bitmap);
    }
    ~Paint() {
        if (dc != target) {
            BitBlt(target, 0, 0, bounds.right, bounds.bottom, dc, 0, 0, SRCCOPY);
            SelectObject(dc, previous);
            DeleteObject(bitmap);
            DeleteDC(dc);
        }
        EndPaint(window, &ps);
    }
};
inline void background(HDC dc, RECT rect, uint32_t tint) {
    HBRUSH b = CreateSolidBrush(rgb(tint));
    FillRect(dc, &rect, b);
    DeleteObject(b);
}
// Anchor the gradient to the entire panel. Native child windows must sample
// their part of it, including the exposed corners around each rounded card.
inline bool skyEnabled() { return themeIndex == 0 && !highContrast; }
inline void panelBackground(HDC dc, HWND w, RECT bounds, uint32_t fallback) {
    if (skyEnabled()) {
        HWND root = GetAncestor(w, GA_ROOT);
        RECT area{};
        GetClientRect(root, &area);
        MapWindowPoints(root, w, reinterpret_cast<POINT *>(&area), 2);
        auto stops = dark ? visual::skyDark : visual::skyLight;
        Gdiplus::Bitmap tint(3, 7, 12, PixelFormat32bppRGB, reinterpret_cast<BYTE *>(stops.data()));
        Gdiplus::Graphics g(dc);
        g.SetInterpolationMode(Gdiplus::InterpolationModeBilinear);
        g.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
        const Gdiplus::RectF destination(static_cast<float>(area.left), static_cast<float>(area.top),
                                        static_cast<float>(area.right - area.left), static_cast<float>(area.bottom - area.top));
        if (g.DrawImage(&tint, destination, .5f, .5f, 2.f, 6.f, Gdiplus::UnitPixel) == Gdiplus::Ok)
            return;
    }
    background(dc, bounds, fallback);
}
enum class Icon { None, Plus, Gear, Copy, Edit, Trash, Palette, Grip, Back, Expand, Check, Search, Pin, Pinned, Star, Starred, Capture };
inline void icon(Gdiplus::Graphics &g, Icon type, float x, float y, float size, uint32_t tint) {
    auto state = g.Save();
    g.TranslateTransform(x, y);
    g.ScaleTransform(size / 20, size / 20);
    Gdiplus::Pen pen(color(tint), 1.5f);
    pen.SetStartCap(Gdiplus::LineCapRound);
    pen.SetEndCap(Gdiplus::LineCapRound);
    auto line = [&](float a, float b, float c, float d) { g.DrawLine(&pen, a, b, c, d); };
    switch (type) {
    case Icon::Capture:
        line(2, 6, 6, 6);
        line(6, 6, 8, 3);
        line(8, 3, 12, 3);
        line(12, 3, 14, 6);
        line(14, 6, 18, 6);
        line(18, 6, 18, 17);
        line(18, 17, 2, 17);
        line(2, 17, 2, 6);
        g.DrawEllipse(&pen, 7.f, 8.f, 6.f, 6.f);
        break;
    case Icon::Star:
    case Icon::Starred: {
        Gdiplus::PointF points[] = {{10, 1.8f}, {12.5f, 7}, {18.2f, 7.8f}, {14.1f, 11.8f},
                                  {15.1f, 17.5f}, {10, 14.8f}, {4.9f, 17.5f}, {5.9f, 11.8f},
                                  {1.8f, 7.8f}, {7.5f, 7}};
        if (type == Icon::Starred) {
            Gdiplus::SolidBrush fill(color(tint));
            g.FillPolygon(&fill, points, 10);
        }
        g.DrawPolygon(&pen, points, 10);
        break;
    }
    case Icon::Pin:
    case Icon::Pinned: {
        Gdiplus::PointF points[] = {{6.4f, 2.4f}, {13.6f, 2.4f}, {12.8f, 9.6f},
                                  {16.4f, 12.8f}, {3.6f, 12.8f}, {7.2f, 9.6f}};
        if (type == Icon::Pinned) {
            Gdiplus::SolidBrush fill(color(tint));
            g.FillPolygon(&fill, points, 6);
        }
        g.DrawPolygon(&pen, points, 6);
        line(10, 12.8f, 10, 18.8f);
        break;
    }
    case Icon::Plus:
        line(10, 4, 10, 16);
        line(4, 10, 16, 10);
        break;
    case Icon::Copy:
        g.DrawRectangle(&pen, 7.f, 7.f, 10.f, 10.f);
        line(13, 4, 4, 4);
        line(4, 4, 4, 13);
        break;
    case Icon::Edit:
        line(4, 15, 5, 11);
        line(5, 11, 14, 2);
        line(14, 2, 18, 6);
        line(18, 6, 9, 15);
        line(9, 15, 4, 15);
        line(3, 7, 3, 18);
        line(3, 18, 15, 18);
        break;
    case Icon::Trash:
        line(3, 5, 17, 5);
        line(7, 2, 13, 2);
        line(5, 5, 6, 18);
        line(6, 18, 14, 18);
        line(14, 18, 15, 5);
        line(8, 8, 8, 15);
        line(12, 8, 12, 15);
        break;
    case Icon::Palette: {
        g.DrawArc(&pen, 2.f, 2.f, 16.f, 16.f, 90.f, 284.f);
        g.DrawBezier(&pen, 17.8f, 12.f, 16.f, 16.f, 8.f, 8.f, 10.f, 18.f);
        Gdiplus::SolidBrush paint(color(tint));
        for (auto point : {Gdiplus::PointF(5, 9), Gdiplus::PointF(9, 5), Gdiplus::PointF(13, 6)})
            g.FillEllipse(&paint, point.X, point.Y, 2.f, 2.f);
        break;
    }
    case Icon::Grip: {
        Gdiplus::SolidBrush dot(color(tint));
        for (float x : {4.f, 11.f})
            for (float y : {4.f, 11.f})
                g.FillEllipse(&dot, x, y, 5.f, 5.f);
        break;
    }
    case Icon::Back:
        line(12, 4, 6, 10);
        line(6, 10, 12, 16);
        break;
    case Icon::Check:
        line(3, 10, 8, 15);
        line(8, 15, 17, 5);
        break;
    case Icon::Expand:
        line(3, 8, 3, 3);
        line(3, 3, 8, 3);
        line(3, 3, 9, 9);
        line(17, 12, 17, 17);
        line(17, 17, 12, 17);
        line(17, 17, 11, 11);
        break;
    case Icon::Search:
        g.DrawEllipse(&pen, 3.f, 3.f, 10.f, 10.f);
        line(12, 12, 18, 18);
        break;
    case Icon::Gear:
        g.DrawEllipse(&pen, 5.f, 5.f, 10.f, 10.f);
        g.DrawEllipse(&pen, 8.f, 8.f, 4.f, 4.f);
        for (int i = 0; i < 8; ++i) {
            float a = i * 3.14159265f / 4;
            line(10 + std::cos(a) * 6, 10 + std::sin(a) * 6, 10 + std::cos(a) * 8, 10 + std::sin(a) * 8);
        }
        break;
    default:
        break;
    }
    g.Restore(state);
}
struct Button {
    Icon glyph = Icon::None;
    bool primary = false, selected = false, hover = false, toggle = false, danger = false;
    std::function<void()> action;
    HWND tooltip = nullptr;
    std::wstring description;
    bool navigation = false, link = false;
    float hoverAmount = 0, hoverStart = 0;
    ULONGLONG hoverChanged = 0, switchChanged = 0;
    float switchStart = 0;
    int swatch = -1;

    float switchPosition() const {
        float target = selected ? 1.f : 0.f;
        if (!switchChanged || !animationsEnabled) return target;
        float t = std::min(1.f, (GetTickCount64() - switchChanged) / 160.f);
        return target + (switchStart - target) * (1 - t) * (1 - t);
    }
};
inline std::map<HWND, Button> buttons;
inline constexpr UINT_PTR switchTimer = 2;
inline void setSelected(HWND w, bool selected) {
    auto &button = buttons.at(w);
    if (button.selected == selected) return;
    if (button.toggle && animationsEnabled) {
        button.switchStart = button.switchPosition();
        button.switchChanged = GetTickCount64();
        if (!SetTimer(w, switchTimer, 15, nullptr)) button.switchChanged = 0;
    }
    button.selected = selected;
    InvalidateRect(w, nullptr, FALSE);
}
inline LRESULT CALLBACK buttonProc(HWND w, UINT m, WPARAM a, LPARAM b, UINT_PTR, DWORD_PTR) {
    auto found = buttons.find(w);
    if (found != buttons.end()) {
        auto &button = found->second;
        constexpr UINT_PTR feedbackTimer = 1;
        if ((m == WM_MOUSEMOVE && !button.hover) || (m == WM_MOUSELEAVE && button.hover)) {
            button.hover = m == WM_MOUSEMOVE;
            if (button.hover) {
                TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, w, 0};
                TrackMouseEvent(&track);
            }
            button.hoverStart = button.hoverAmount;
            button.hoverChanged = GetTickCount64();
            if (!animationsEnabled || !SetTimer(w, feedbackTimer, 15, nullptr))
                button.hoverAmount = button.hover ? 1.f : 0.f;
            InvalidateRect(w, nullptr, FALSE);
        }
        if (m == WM_TIMER && a == feedbackTimer) {
            float t = animationsEnabled ? std::min(1.f, (GetTickCount64() - button.hoverChanged) / 120.f) : 1.f;
            float target = button.hover ? 1.f : 0.f;
            button.hoverAmount = target + (button.hoverStart - target) * (1 - t) * (1 - t);
            if (t >= 1.f) KillTimer(w, feedbackTimer);
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        if (m == WM_TIMER && a == switchTimer) {
            if (!animationsEnabled || GetTickCount64() - button.switchChanged >= 160) {
                button.switchChanged = 0;
                KillTimer(w, switchTimer);
            }
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        if (m == WM_NCDESTROY) {
            if (found->second.tooltip)
                DestroyWindow(found->second.tooltip);
            buttons.erase(found);
            RemoveWindowSubclass(w, buttonProc, 1);
        }
    }
    return DefSubclassProc(w, m, a, b);
}
inline HWND button(HWND parent, const wchar_t *title, std::function<void()> action, Icon glyph = Icon::None,
                   bool primary = false, std::wstring tooltipText = {}) {
    HWND w = control(parent, L"BUTTON", title, WS_TABSTOP | BS_OWNERDRAW);
    buttons[w] = {glyph, primary, false, false, false, false, std::move(action), nullptr, title};
    if (glyph != Icon::None || !tooltipText.empty()) {
        if (!tooltipText.empty()) buttons[w].description = std::move(tooltipText);
        HWND tooltip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr,
                                       WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX, CW_USEDEFAULT, CW_USEDEFAULT,
                                       CW_USEDEFAULT, CW_USEDEFAULT, parent, nullptr, instance, nullptr);
        buttons[w].tooltip = tooltip;
        TOOLINFOW info{};
        info.cbSize = sizeof(info);
        info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
        info.hwnd = parent;
        info.uId = reinterpret_cast<UINT_PTR>(w);
        info.lpszText = buttons[w].description.data();
        SendMessageW(tooltip, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&info));
    }
    SetWindowSubclass(w, buttonProc, 1, 0);
    return w;
}
inline bool command(LPARAM source) {
    auto found = buttons.find(reinterpret_cast<HWND>(source));
    if (found == buttons.end())
        return false;
    auto action = found->second.action;
    if (action)
        action();
    return true;
}
inline uint32_t blend(uint32_t from, uint32_t to, float amount) {
    uint32_t result = 0;
    for (int shift : {0, 8, 16}) {
        int a = (from >> shift) & 255, b = (to >> shift) & 255;
        result |= static_cast<uint32_t>(std::lround(a + (b - a) * amount)) << shift;
    }
    return result;
}
// Keep owner-drawn controls and the RichEdit canvas on the same paper as the parent.
inline uint32_t cardBackground(HWND card) {
    const auto &p = palette();
    const bool hovered = GetPropW(card, L"CardHovered") != nullptr;
    auto tint = reinterpret_cast<UINT_PTR>(GetPropW(card, L"NoteTint"));
    if (!tint || highContrast)
        return hovered ? p.hover : p.elevated;
    return blend(p.elevated, static_cast<uint32_t>(tint), (dark ? .16f : .26f) + (hovered ? .035f : 0.f));
}
inline void drawButton(DRAWITEMSTRUCT *item) {
    auto found = buttons.find(item->hwndItem);
    if (found == buttons.end())
        return;
    const auto &b = found->second;
    const auto &p = palette();
    HWND w = item->hwndItem;
    RECT r = item->rcItem;
    wchar_t parentClass[64]{};
    GetClassNameW(GetParent(w), parentClass, 64);
    bool cardSurface =
        wcscmp(parentClass, L"ClipboardNotes.Card") == 0 || wcscmp(parentClass, L"ClipboardNotes.Quick") == 0;
    uint32_t surface =
        cardSurface ? cardBackground(GetParent(w)) : p.background;
    if (b.toggle || b.swatch >= 0)
        surface = p.elevated;
    const bool onSky = skyEnabled() && (wcscmp(parentClass, L"ClipboardNotes.Panel") == 0 ||
        (wcscmp(parentClass, L"ClipboardNotes.Settings") == 0 && (b.navigation || b.glyph == Icon::Back)) ||
        wcscmp(parentClass, L"ClipboardNotes.Quick") == 0);
    if (onSky) panelBackground(item->hDC, w, r, surface);
    else background(item->hDC, r, surface);
    Gdiplus::Graphics g(item->hDC);
    g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    bool disabled = (item->itemState & ODS_DISABLED) != 0;
    bool pressed = !disabled && (item->itemState & ODS_SELECTED);
    bool selected = b.selected && !b.toggle;
    bool emphasized = b.primary || ((b.navigation || highContrast) && selected);
    uint32_t fill = emphasized ? p.accent : selected ? p.soft :
                    (b.glyph == Icon::None && !b.link ? p.elevated : surface);
    uint32_t tint = emphasized ? onAccent() : (b.danger ? dangerColor() : (selected || b.link) ? p.accent : secondary());
    if (disabled) {
        fill = surface;
        tint = highContrast ? systemColor(COLOR_GRAYTEXT) : secondary();
    } else if (!highContrast) {
        fill = blend(fill, emphasized ? textColor() : p.strong, pressed ? .3f : b.hoverAmount * .18f);
    }
    float inset = pressed && !b.toggle && animationsEnabled ? static_cast<float>(px(w, 1)) : 0.f;
    bool outlined = (highContrast && !b.toggle) || (b.navigation && selected);
    round(g, {inset + .5f, inset + .5f, r.right - inset * 2 - 1, r.bottom - inset * 2 - 1},
          static_cast<float>(px(w, b.navigation || b.primary ? 16 : visual::controlRadius)), fill, selected ? p.accent : p.border,
          outlined ? static_cast<float>(px(w, 1)) : 0.f, !onSky || fill != surface);
    if (b.swatch >= 0) {
        float scale = GetDpiForWindow(w) / 96.f;
        float cx = r.right * .5f, cy = static_cast<float>(px(w, 18));
        Gdiplus::SolidBrush sample(color(highContrast ? textColor() : visual::palettes[b.swatch * 2].accent));
        g.FillEllipse(&sample, cx - 13 * scale, cy - 13 * scale, 26 * scale, 26 * scale);
        if (b.swatch == themeIndex) {
            Gdiplus::Pen ring(color(highContrast ? textColor() : p.accent), scale);
            g.DrawEllipse(&ring, cx - 15 * scale, cy - 15 * scale, 30 * scale, 30 * scale);
            icon(g, Icon::Check, cx - 9 * scale, cy - 9 * scale, 18 * scale, highContrast ? surface : 0xFFFFFF);
        }
        RECT caption = r;
        caption.top += px(w, 32);
        label(item->hDC, w, text(w).substr(0, 2), caption, 12, textColor(), DT_CENTER | DT_VCENTER | DT_SINGLELINE);
    } else if (b.glyph == Icon::Plus)
        label(item->hDC, w, L"＋ 新建", r, 14, tint, DT_CENTER | DT_VCENTER | DT_SINGLELINE, true);
    else if (b.glyph != Icon::None)
        icon(g, b.glyph, (r.right - px(w, 16)) / 2.f, (r.bottom - px(w, 16)) / 2.f,
             static_cast<float>(px(w, 16)), tint);
    else {
        RECT tr = r;
        tr.left += px(w, 6);
        tr.right -= px(w, b.toggle ? 52 : 6);
        label(item->hDC, w, text(w), tr, b.navigation ? 14 : 12, tint,
              (b.toggle ? DT_LEFT : DT_CENTER) | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS, b.navigation);
        if (b.toggle) {
            const float position = b.switchPosition();
            float x = static_cast<float>(r.right - px(w, 46)), y = (r.bottom - px(w, 22)) / 2.f;
            round(g, {x, y, static_cast<float>(px(w, 40)), static_cast<float>(px(w, 22))},
                  static_cast<float>(px(w, 11)), disabled ? p.border : blend(p.strong, p.accent, position));
            Gdiplus::SolidBrush brush(color(highContrast ? (b.selected ? onAccent() : p.background) : 0xFFFFFF));
            g.FillEllipse(&brush, x + px(w, 2) + position * px(w, 18), y + px(w, 2), static_cast<float>(px(w, 18)),
                          static_cast<float>(px(w, 18)));
        }
    }
    if (item->itemState & ODS_FOCUS) {
        RECT focus = r;
        InflateRect(&focus, -px(w, 3), -px(w, 3));
        DrawFocusRect(item->hDC, &focus);
    }
}
inline HWND edit(HWND parent, bool multiline, bool readonly = false, bool scrollable = true) {
    HWND w = control(
        parent, MSFTEDIT_CLASS, L"",
        WS_TABSTOP | ES_NOHIDESEL |
            (multiline ? (ES_MULTILINE | ES_WANTRETURN | (scrollable ? ES_AUTOVSCROLL | WS_VSCROLL : 0)) : ES_AUTOHSCROLL) |
            (readonly ? ES_READONLY : 0));
    // Only the read-only full-height note and its measuring control have mixed font sizes.
    SendMessageW(w, EM_SETTEXTMODE, readonly && !scrollable ? TM_RICHTEXT : TM_PLAINTEXT, 0);
    SendMessageW(w, EM_EXLIMITTEXT, 0, 4 * 1024 * 1024);
    SendMessageW(w, EM_SETEVENTMASK, 0, ENM_CHANGE | ENM_KEYEVENTS);
    return w;
}
inline void styleEdit(HWND w, bool multiline = true, bool surface = true) {
    const auto surfaceColor = cardBackground(GetParent(w));
    const auto note = reinterpret_cast<INT_PTR>(GetPropW(w, L"NoteHeading"));
    SendMessageW(w, EM_SETBKGNDCOLOR, 0, rgb(surface ? surfaceColor : palette().background));
    CHARFORMAT2W f{};
    f.cbSize = sizeof(f);
    f.dwMask = CFM_COLOR | CFM_FACE | CFM_SIZE;
    f.crTextColor = rgb(textColor());
    f.yHeight = (multiline ? 14 : 13) * 15;
    if (note)
        f.dwMask |= CFM_BOLD;
    lstrcpyW(f.szFaceName, L"Segoe UI");
    // Preserve selection when changing the theme, including in read-only text.
    CHARRANGE selection{};
    if (note)
        SendMessageW(w, EM_EXGETSEL, 0, reinterpret_cast<LPARAM>(&selection));
    SendMessageW(w, EM_SETCHARFORMAT, SCF_ALL, reinterpret_cast<LPARAM>(&f));
    if (note)
        SendMessageW(w, EM_SETSEL, 0, -1);
    PARAFORMAT2 para{};
    para.cbSize = sizeof(para);
    para.dwMask = PFM_SPACEAFTER;
    para.dySpaceAfter = note ? 45 : 30;
    SendMessageW(w, EM_SETPARAFORMAT, 0, reinterpret_cast<LPARAM>(&para));
    if (note > 1) {
        SendMessageW(w, EM_SETSEL, 0, note - 1);
        f.dwMask = CFM_BOLD | CFM_SIZE;
        f.dwEffects = CFE_BOLD;
        f.yHeight = 17 * 15;
        SendMessageW(w, EM_SETCHARFORMAT, SCF_SELECTION, reinterpret_cast<LPARAM>(&f));
    }
    if (note)
        SendMessageW(w, EM_EXSETSEL, 0, reinterpret_cast<LPARAM>(&selection));
}
inline DWORD CALLBACK readNoteText(DWORD_PTR cookie, LPBYTE buffer, LONG capacity, LONG *written) {
    auto &remaining = *reinterpret_cast<std::wstring_view *>(cookie);
    size_t count = std::min(remaining.size(), static_cast<size_t>(capacity) / sizeof(wchar_t));
    *written = static_cast<LONG>(count * sizeof(wchar_t));
    std::memcpy(buffer, remaining.data(), *written);
    remaining.remove_prefix(count);
    return 0;
}
inline void setPlainText(HWND w, std::wstring_view remaining) {
    // Force Unicode text even for literal RTF and OCR output from untrusted images.
    EDITSTREAM input{reinterpret_cast<DWORD_PTR>(&remaining), 0, readNoteText};
    SendMessageW(w, EM_STREAMIN, SF_TEXT | SF_UNICODE, reinterpret_cast<LPARAM>(&input));
    if (input.dwError || !remaining.empty())
        throw std::runtime_error("Cannot display plain text");
    SendMessageW(w, EM_SETSEL, 0, 0);
    SendMessageW(w, EM_EMPTYUNDOBUFFER, 0, 0);
}
inline void setNoteText(HWND w, const std::wstring &body) {
    // The property is one plus the UTF-16 heading length. Zero denotes a regular edit control.
    const auto line = body.find_first_of(L"\r\n\v\f\x85\u2028\u2029");
    SetPropW(w, L"NoteHeading", reinterpret_cast<HANDLE>(line <= 50 ? line + 1 : 1));
    setPlainText(w, body.empty() ? std::wstring_view(L"空白便签") : std::wstring_view(body));
    styleEdit(w);
}
inline void shape(HWND w, int radius) {
    RECT r;
    GetClientRect(w, &r);
    SetWindowRgn(w, CreateRoundRectRgn(0, 0, r.right + 1, r.bottom + 1, px(w, radius * 2), px(w, radius * 2)),
                 TRUE);
    MARGINS margins{1, 1, 1, 1};
    DwmExtendFrameIntoClientArea(w, &margins);
}
inline void registerClass(const wchar_t *name, WNDPROC proc, bool shadow = true) {
    WNDCLASSEXW c{};
    c.cbSize = sizeof(c);
    c.hInstance = instance;
    c.lpfnWndProc = proc;
    c.lpszClassName = name;
    c.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    c.style = CS_DBLCLKS | (shadow ? CS_DROPSHADOW : 0);
    if (!RegisterClassExW(&c))
        throw std::runtime_error("Window class registration failed");
}
} // namespace ui
