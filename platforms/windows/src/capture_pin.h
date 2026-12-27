#pragma once
#include "capture_ocr.h"
#include "capture_key_ui.h"
#include "capture_pin_view.h"
#include "capture_annotation.h"

namespace screen {
struct Pins {
    enum { OriginalSize = 1000, ToggleBorder, Annotate, Thumbnail, OpacityBase = 1100 };
    static constexpr UINT_PTR RefineTimer = 1;
    struct State {
        Image image;
        double scale;
        int opacity = 100, remainder = 0;
        bool resizing = false, borderless = false;
        HWND tip = nullptr;
        double expandedScale = 0;
        Image original{};
        Annotations history{};
    };
    std::function<bool(HWND, const Frame &)> copyImage;
    std::function<void(HWND)> annotate;
    const capture_keys::Bindings *keys = nullptr;
    Recognition *ocr = nullptr;
    std::map<HWND, State> images;
    void clear() {
        while (!images.empty()) DestroyWindow(images.begin()->first);
    }
    static void disableSystemFrame(HWND w) {
        const DWMNCRENDERINGPOLICY policy = DWMNCRP_DISABLED;
        DwmSetWindowAttribute(w, DWMWA_NCRENDERING_POLICY, &policy, sizeof(policy));
        const BOOL disable = TRUE;
        DwmSetWindowAttribute(w, DWMWA_TRANSITIONS_FORCEDISABLED, &disable, sizeof(disable));
#ifdef DWMWA_COLOR_NONE
        // Windows 10 ignores these Windows 11 decoration preferences.
        const DWM_WINDOW_CORNER_PREFERENCE corners = DWMWCP_DONOTROUND;
        const COLORREF border = DWMWA_COLOR_NONE;
        DwmSetWindowAttribute(w, DWMWA_WINDOW_CORNER_PREFERENCE, &corners, sizeof(corners));
        DwmSetWindowAttribute(w, DWMWA_BORDER_COLOR, &border, sizeof(border));
#endif
    }
    static Image textCard(const std::wstring &text, float ratio) {
        using namespace Gdiplus;
        if (text.size() > 4096 || text.find_first_not_of(L" \t\n\r") == std::wstring::npos)
            throw std::runtime_error(u8"请复制一段较短的非空文字。");
        FontFamily chinese(L"Microsoft YaHei UI");
        Font font(chinese.IsAvailable() ? &chinese : FontFamily::GenericSansSerif(), 16 * ratio, FontStyleRegular, UnitPixel);
        Bitmap sample(1, 1);
        Graphics measure(&sample);
        const float pad = 16 * ratio;
        RectF limit(0, 0, 520 * ratio, 1000000.f), size;
        if (measure.MeasureString(text.c_str(), -1, &font, limit, &size) != Ok)
            throw std::runtime_error(u8"无法排版剪贴板文字。");
        const int w = int(std::ceil(std::min(limit.Width, size.Width + 2) + 2 * pad));
        const int h = int(std::ceil(size.Height + 2 * pad));
        if (h > 16384 || count(w, h) > 16'000'000) throw std::runtime_error(u8"文字过长，请缩短后重试。");
        auto result = Frame::allocate(w, h);
        Bitmap bitmap(w, h, w * 4, PixelFormat32bppARGB, result->bits);
        Graphics g(&bitmap);
        SolidBrush ink(Color::Black);
        g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
        if (g.Clear(Color::White) != Ok ||
            g.DrawString(text.c_str(), -1, &font, RectF(pad, pad, w - 2 * pad, h - 2 * pad), nullptr, &ink) != Ok)
            throw std::runtime_error(u8"无法绘制剪贴板文字。");
        return result;
    }
    void fromClipboard(HWND owner) {
        const auto content = clipboard::read(owner);
        if (content.busy) throw std::runtime_error(u8"剪贴板正忙，请重试。");
        if (content.body.empty()) throw std::runtime_error(u8"请先复制一张图片或一段文字。");
        POINT cursor{};
        GetCursorPos(&cursor);
        MONITORINFO info{sizeof(info), {}, {}, 0};
        if (!GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &info))
            throw std::runtime_error(u8"找不到显示器。");
        Image image;
        if (content.image) {
            auto bitmap = clipboard::bitmap(content.body);
            if (!bitmap) throw std::runtime_error(u8"无法读取剪贴板图片。");
            image = Frame::decode(*bitmap);
        } else image = textCard(ui::wide(content.body), GetDpiForWindow(owner) / 96.f);
        const double scale = pin_view::fitScale(image->w, image->h, info.rcWork);
        RECT position = centered(info.rcWork, std::max(1, int(std::round(image->w * scale))),
                                 std::max(1, int(std::round(image->h * scale))));
        add(image, position, info.rcWork);
    }
    void checkCapacity(size_t total, HWND replacing = nullptr) const {
        for (const auto &[hwnd, pin] : images) {
            if (hwnd == replacing) continue;
            total += pin.image->size() + (pin.original && pin.image != pin.original ? pin.original->size() : 0);
        }
        if ((!replacing && images.size() >= 8) || total > 64'000'000 * 4)
            throw std::runtime_error(u8"贴图已达上限，请先关闭其他贴图。");
    }
    HWND add(const Image &image, RECT anchor, RECT monitor) {
        checkCapacity(image->size());
        const double scale = pin_view::fitScale(image->w, image->h, monitor);
        const RECT r = pin_view::place(image->w, image->h, scale, anchor, {anchor.left, anchor.top}, &monitor);
        HWND window = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_LAYERED, L"ClipboardNotes.Pin",
                                      L"桌面贴图 · 滚轮缩放，Ctrl+滚轮调整不透明度，中键原始大小，右键操作，双击关闭",
                                      WS_POPUP, r.left, r.top, width(r), height(r), nullptr, nullptr, ui::instance, this);
        if (!window) throw std::runtime_error(u8"无法创建贴图。");
        try {
            disableSystemFrame(window);
            images.emplace(window, State{image, scale});
            setOpacity(window, 100);
            auto &tip = images.at(window).tip;
            tip = CreateWindowExW(WS_EX_TOPMOST, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_ALWAYSTIP,
                                  CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT, CW_USEDEFAULT,
                                  window, nullptr, ui::instance, nullptr);
            TOOLINFOW info{};
            info.cbSize = sizeof(info);
            info.uFlags = TTF_IDISHWND | TTF_SUBCLASS;
            info.hwnd = window;
            info.uId = reinterpret_cast<UINT_PTR>(window);
            info.lpszText = const_cast<wchar_t *>(L"右键标注或切换无边框 · Shift 双击切换缩略图 · 双击关闭");
            SendMessageW(tip, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&info));
        } catch (...) {
            DestroyWindow(window);
            throw;
        }
        ShowWindow(window, SW_SHOW);
        UpdateWindow(window);
        return window;
    }
    void setOpacity(HWND w, int percent) {
        // DWM composites the entire window. Copy, save and OCR always share
        // the original opaque pixels, regardless of zoom or window opacity.
        if (!SetLayeredWindowAttributes(w, 0, BYTE(pin_view::alpha(percent)), LWA_ALPHA))
            throw std::runtime_error(u8"无法调整贴图不透明度。");
        images.at(w).opacity = percent;
    }
    void resize(HWND w, int action, POINT pivot, int delta = 0) {
        auto &state = images.at(w);
        const auto &image = *state.image;
        RECT old{};
        if (!GetWindowRect(w, &old) || IsRectEmpty(&old)) return;
        if (!PtInRect(&old, pivot)) pivot = {old.left + width(old) / 2, old.top + height(old) / 2};
        MONITORINFO info{sizeof(info), {}, {}, 0};
        const RECT *limit = nullptr;
        double scale = 1.;
        if (action == Thumbnail) {
            if (state.expandedScale) {
                scale = state.expandedScale;
                state.expandedScale = 0;
            } else {
                const auto longest = std::max(image.w, image.h);
                scale = std::max(std::min(1., 32. / longest),
                                 std::min(state.scale / 2, double(ui::px(w, 144)) / longest));
                if (scale >= state.scale) return;
                state.expandedScale = state.scale;
            }
        } else if (action == capture_keys::Fit) {
            if (!GetMonitorInfoW(MonitorFromWindow(w, MONITOR_DEFAULTTONEAREST), &info)) return;
            limit = &info.rcMonitor;
            scale = pin_view::fitScale(image.w, image.h, *limit);
        } else if (action != OriginalSize) {
            scale = pin_view::zoomScale(image.w, image.h, state.scale, delta);
        }
        if (action != Thumbnail) state.expandedScale = 0;
        RECT r = pin_view::place(image.w, image.h, scale, old, pivot, limit);
        state.scale = scale; // Keep fractional wheel input even when dimensions round to the same pixel.
        if (EqualRect(&old, &r)) return;
        if (!SetWindowPos(w, nullptr, r.left, r.top, width(r), height(r),
                          SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS))
            throw std::runtime_error(u8"无法调整贴图大小。");
        // During a burst of wheel events, defer costly halftone filtering
        // until the final size settles. Moving or fading never resamples.
        if (state.resizing) KillTimer(w, RefineTimer);
        state.resizing = delta && scale < 1. && SetTimer(w, RefineTimer, 90, nullptr);
        InvalidateRect(w, nullptr, FALSE);
    }
    void perform(HWND w, int action, const POINT *anchor = nullptr) {
        using namespace capture_keys;
        if (action == Annotate || action == Edit) {
            annotate(w);
            return;
        }
        if (action == ToggleBorder) {
            auto &state = images.at(w);
            state.borderless = !state.borderless;
            SendMessageW(state.tip, TTM_ACTIVATE, !state.borderless, 0);
            InvalidateRect(w, nullptr, FALSE);
            return;
        }
        if (action >= OpacityBase + 10 && action <= OpacityBase + 100) {
            images.at(w).remainder = 0;
            setOpacity(w, action - OpacityBase);
            return;
        }
        if (action == ZoomIn || action == ZoomOut || action == Fit || action == OriginalSize || action == Thumbnail) {
            POINT pivot{};
            if (action == Thumbnail) {
                RECT r{};
                GetWindowRect(w, &r);
                pivot = {r.left + width(r) / 2, r.top + height(r) / 2};
            } else if (anchor) pivot = *anchor;
            else GetCursorPos(&pivot);
            resize(w, action, pivot, action == ZoomIn ? WHEEL_DELTA : action == ZoomOut ? -WHEEL_DELTA : 0);
            return;
        }
        auto image = images.at(w).image;
        if (action == Copy && !copyImage(w, *image)) throw std::runtime_error(u8"复制失败，请重试。");
        if (action == Save) {
            const auto path = imagePath(w, true);
            if (!path.empty() && !image->save(path)) throw std::runtime_error(u8"无法保存 PNG。");
        }
        if (action == Text) ocr->recognize(image);
        if (action == Close) DestroyWindow(w);
    }
    HMENU actionsMenu(HWND w) const {
        using namespace capture_keys;
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING | (images.at(w).borderless ? MF_CHECKED : 0), ToggleBorder, L"无边框");
        AppendMenuW(menu, MF_STRING, Annotate, (L"标注" + hint(*keys, Edit)).c_str());
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        for (int action : {Copy, Save, Text, ZoomIn, ZoomOut, Fit, Close}) {
            if (action == ZoomIn || action == Close) AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
            if (action == ZoomIn) {
                const int opacity = images.at(w).opacity;
                HMENU levels = CreatePopupMenu();
                for (int n = 100; n >= 10; n -= 10)
                    AppendMenuW(levels, MF_STRING | (n == opacity ? MF_CHECKED : 0), OpacityBase + n,
                                (std::to_wstring(n) + L"%").c_str());
                auto title = L"不透明度 " + std::to_wstring(opacity) + L"%\tCtrl+滚轮";
                AppendMenuW(menu, MF_POPUP, reinterpret_cast<UINT_PTR>(levels), title.c_str());
                AppendMenuW(menu, MF_STRING, OriginalSize, L"原始大小 (100%)\t中键");
            }
            if (action == Fit) AppendMenuW(menu, MF_STRING, Thumbnail,
                images.at(w).expandedScale ? L"还原贴图\tShift+双击" : L"缩略图\tShift+双击");
            std::wstring label = definitions[action].label;
            auto hotkeys = names(*keys, action);
            if (!hotkeys.empty()) label += L"\t" + hotkeys;
            AppendMenuW(menu, MF_STRING, action, label.c_str());
        }
        return menu;
    }
    void menu(HWND w) {
        HMENU menu = actionsMenu(w);
        POINT p{};
        GetCursorPos(&p);
        SetForegroundWindow(w);
        auto action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, p.x, p.y, 0, w, nullptr);
        DestroyMenu(menu);
        if (action && images.count(w)) perform(w, action, &p);
    }
    static LRESULT CALLBACK proc(HWND w, UINT m, WPARAM a, LPARAM b) {
        if (m == WM_NCCREATE)
            SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW *>(b)->lpCreateParams));
        if (m == WM_NCCALCSIZE || m == WM_NCPAINT) return 0;
        if (m == WM_NCACTIVATE || m == WM_ERASEBKGND) return TRUE;
        auto *self = reinterpret_cast<Pins *>(GetWindowLongPtrW(w, GWLP_USERDATA));
        if (!self) return DefWindowProcW(w, m, a, b);
        auto it = self->images.find(w);
        if (it == self->images.end()) return DefWindowProcW(w, m, a, b);
        try {
            auto &state = it->second;
            switch (m) {
            case WM_PAINT: {
                PAINTSTRUCT ps{};
                HDC dc = BeginPaint(w, &ps);
                RECT r{};
                GetClientRect(w, &r);
                state.image->draw(dc, r, state.resizing);
                if (!state.borderless) {
                    const auto brush = static_cast<HBRUSH>(GetStockObject(DC_BRUSH));
                    const int thickness = ui::px(w, 2);
                    for (int i = 0; i < thickness && !IsRectEmpty(&r); ++i) {
                        SetDCBrushColor(dc, i == 0 && thickness > 1 ? RGB(18, 59, 80) : RGB(51, 204, 255));
                        FrameRect(dc, &r, brush);
                        InflateRect(&r, -1, -1);
                    }
                }
                EndPaint(w, &ps);
                return 0;
            }
            case WM_TIMER:
                if (a == RefineTimer && state.resizing) {
                    KillTimer(w, RefineTimer);
                    state.resizing = false;
                    InvalidateRect(w, nullptr, FALSE);
                }
                return 0;
            case WM_DPICHANGED: return 0; // Keep physical image pixels when dragged across displays.
            case WM_LBUTTONDOWN:
                SetFocus(w);
                SendMessageW(w, WM_NCLBUTTONDOWN, HTCAPTION, GetMessagePos());
                return 0;
            case WM_LBUTTONDBLCLK:
            case WM_NCLBUTTONDBLCLK:
                if (GetKeyState(VK_SHIFT) & 0x8000) self->perform(w, Thumbnail);
                else DestroyWindow(w);
                return 0;
            case WM_MBUTTONDOWN:
                self->perform(w, OriginalSize);
                return 0;
            case WM_MOUSEWHEEL: {
                const int delta = GET_WHEEL_DELTA_WPARAM(a);
                if (GET_KEYSTATE_WPARAM(a) & MK_CONTROL) {
                    const int opacity = pin_view::wheelOpacity(state.opacity, delta, state.remainder);
                    if (opacity != state.opacity) self->setOpacity(w, opacity);
                } else {
                    state.remainder = 0;
                    self->resize(w, delta > 0 ? capture_keys::ZoomIn : capture_keys::ZoomOut,
                                 {GET_X_LPARAM(b), GET_Y_LPARAM(b)}, delta);
                }
                return 0;
            }
            case WM_CONTEXTMENU:
                self->menu(w);
                return 0;
            case WM_NCDESTROY:
                self->images.erase(it);
                break;
            }
        } catch (const std::exception &e) {
            MessageBoxW(w, ui::wide(e.what()).c_str(), L"桌面贴图", MB_ICONWARNING);
        }
        return DefWindowProcW(w, m, a, b);
    }
};
} // namespace screen
