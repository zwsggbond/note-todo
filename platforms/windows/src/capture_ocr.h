#pragma once
#include "capture_image.h"
#include "offline_ocr.h"
#include <future>
#include <utility>

namespace screen {
// The UI owns the future. A worker never touches an HWND or app state.
// Closing the progress window discards that job; the next job waits for it
// to wind down. Join before GDI+ shutdown even if the app quits mid-decode.
struct Recognition {
    static constexpr UINT_PTR Timer = 9;
    HWND owner = nullptr, window = nullptr, editor = nullptr;
    HWND copy = nullptr, draft = nullptr, close = nullptr;
    std::function<bool(const std::wstring &)> newDraft;
    std::function<bool(HWND, const std::wstring &)> copyText;
    struct Output {
        std::wstring text;
        std::vector<offline_ocr::detail::Located> fragments;
    };
    using Receive = std::function<void(Output &&)>;
    std::atomic_bool cancelled{false};
    std::future<Output> worker;
    Receive receive;
    void cancelSelection() {
        if (!receive) return;
        receive = {};
        cancelled = true;
    }
    std::wstring status;

    void shutdown() {
        cancelSelection();
        if (window) DestroyWindow(window);
        if (worker.valid()) {
            KillTimer(owner, Timer);
            worker.wait();
            worker = {};
        }
    }
    bool available() const {
        if (window) {
            SetForegroundWindow(window);
            if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
            MessageBeep(MB_ICONINFORMATION);
            return false;
        }
        if (worker.valid()) {
            MessageBoxW(owner, L"上一次识别正在结束，请稍后重试。", L"提取文字", MB_OK | MB_ICONINFORMATION);
            return false;
        }
        return true;
    }
    void layout() {
        RECT r{};
        GetClientRect(window, &r);
        const int w = MulDiv(width(r), 96, GetDpiForWindow(window));
        const int h = MulDiv(height(r), 96, GetDpiForWindow(window));
        if (!close) return;
        ui::move(editor, 16, 44, w - 32, h - 104);
        ui::move(close, 16, h - 46, 66, 32);
        ui::move(copy, w - 202, h - 46, 90, 32);
        ui::move(draft, w - 104, h - 46, 88, 32);
        ui::styleEdit(editor);
    }
    bool edited() const { return editor && SendMessageW(editor, EM_GETMODIFY, 0, 0); }
    void message(std::wstring value) {
        status = std::move(value);
        InvalidateRect(window, nullptr, FALSE);
    }
    std::wstring selectedOrAll() const {
        CHARRANGE range{};
        SendMessageW(editor, EM_EXGETSEL, 0, reinterpret_cast<LPARAM>(&range));
        if (range.cpMin == range.cpMax) return ui::text(editor);
        // RichEdit counts a paragraph break as one position but can return CRLF.
        std::wstring selected(size_t(range.cpMax - range.cpMin) * 2 + 1, 0);
        const auto n = SendMessageW(editor, EM_GETSELTEXT, 0, reinterpret_cast<LPARAM>(selected.data()));
        selected.resize(static_cast<size_t>(n));
        return selected;
    }
    void copySelection() {
        if (!IsWindowEnabled(copy)) return;
        auto content = selectedOrAll();
        if (content.empty()) return message(L"请先输入文字");
        message(copyText(window, content) ? L"已复制文字" : L"复制失败，请重试");
    }
    static LRESULT CALLBACK editorProc(HWND w, UINT m, WPARAM a, LPARAM b, UINT_PTR id, DWORD_PTR data) {
        if (m == WM_COPY) {
            auto *self = reinterpret_cast<Recognition *>(data);
            try { self->copySelection(); }
            catch (...) { self->message(L"复制失败，请重试"); }
            return 0;
        }
        if (m == WM_NCDESTROY) RemoveWindowSubclass(w, editorProc, id);
        return DefSubclassProc(w, m, a, b);
    }
    void open() {
        POINT pt{};
        GetCursorPos(&pt);
        MONITORINFO info{sizeof(info), {}, {}, 0};
        GetMonitorInfoW(MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST), &info);
        window = CreateWindowExW(WS_EX_TOPMOST | WS_EX_CONTROLPARENT, L"ClipboardNotes.Recognition",
                                 L"提取文字 · note-todo", WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
                                 info.rcWork.left, info.rcWork.top, 1, 1, nullptr, nullptr, ui::instance, this);
        if (!window) throw std::runtime_error(u8"无法打开识别窗口。");
        editor = ui::edit(window, true);
        SetWindowSubclass(editor, editorProc, 1, reinterpret_cast<DWORD_PTR>(this));
        SendMessageW(editor, EM_SETREADONLY, TRUE, 0);
        SendMessageW(editor, EM_SETEVENTMASK, 0, ENM_SELCHANGE);
        copy = ui::button(window, L"复制全部", [this] { copySelection(); });
        draft = ui::button(window, L"新建便签", [this] {
            const auto content = ui::text(editor);
            if (content.find_first_not_of(L" \r\n\t") == std::wstring::npos)
                return message(L"请先输入文字");
            if (newDraft(content)) DestroyWindow(window);
            else {
                // Keep the result available while the user handles their previous draft.
                message(L"请先保存或取消当前便签，识别结果已保留");
                SetWindowPos(window, HWND_NOTOPMOST, 0, 0, 0, 0,
                             SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
            }
        }, ui::Icon::None, true);
        close = ui::button(window, L"取消", [this] { SendMessageW(window, WM_CLOSE, 0, 0); });
        EnableWindow(copy, FALSE);
        EnableWindow(draft, FALSE);
        message(L"正在本机提取文字…");
        RECT bounds = centered(info.rcWork, std::min(width(info.rcWork), ui::px(window, 536)),
                               std::min(height(info.rcWork), ui::px(window, 420)));
        SetWindowPos(window, HWND_TOPMOST, bounds.left, bounds.top, width(bounds), height(bounds), SWP_SHOWWINDOW);
        SetForegroundWindow(window);
        layout();
    }
    void result(const std::wstring &text) {
        ui::setPlainText(editor, text);
        SendMessageW(editor, EM_SETMODIFY, FALSE, 0);
        SendMessageW(editor, EM_SETREADONLY, FALSE, 0);
        SetWindowTextW(close, L"关闭");
        EnableWindow(copy, TRUE);
        EnableWindow(draft, TRUE);
        message(text.empty() ? L"没有识别出文字，可重新选取清晰的图片" : L"已离线识别，可编辑文字后复制或新建便签");
        if (GetForegroundWindow() == window) SetFocus(editor);
    }
    void poll() {
        if (!worker.valid() || worker.wait_for(std::chrono::seconds(0)) != std::future_status::ready) return;
        KillTimer(owner, Timer);
        auto deliver = std::exchange(receive, {});
        try {
            auto output = worker.get();
            if (deliver) deliver(std::move(output));
            else if (window) result(output.text);
        } catch (const std::exception &e) {
            if (deliver) deliver({});
            else if (window) {
                DestroyWindow(window);
                MessageBoxW(owner, ui::wide(e.what()).c_str(), L"无法提取文字", MB_OK | MB_ICONWARNING);
            }
        } catch (...) {
            if (deliver) deliver({});
            else if (window) {
                DestroyWindow(window);
                MessageBoxW(owner, L"本机文字识别失败。", L"提取文字", MB_OK | MB_ICONWARNING);
            }
        }
    }
    bool start(std::function<Image()> load, Receive inlineResult = {}, RECT crop = {}) {
        if (!available()) return false;
        try {
            cancelled = false;
            receive = std::move(inlineResult);
            if (!receive) open();
            if (!SetTimer(owner, Timer, 80, nullptr)) throw std::runtime_error(u8"无法启动识别任务。");
            worker = std::async(std::launch::async, [this, crop, load = std::move(load), locate = bool(receive)]() mutable {
                const auto frame = load();
                load = {}; // Release encoded clipboard bytes before allocating model buffers.
                Output output;
                // Read a region of the existing frozen frame, with its original row stride.
                if (IsRectEmpty(&crop)) crop = {0, 0, frame->w, frame->h};
                if (crop.left < 0 || crop.top < 0 || crop.right > frame->w || crop.bottom > frame->h)
                    throw std::runtime_error(u8"识别区域超出图片范围。");
                const auto *first = frame->pixels() + (size_t(crop.top) * frame->w + crop.left) * 4;
                output.text = offline_ocr::recognize(first, width(crop), height(crop),
                                                     locate ? &output.fragments : nullptr, &cancelled, frame->w);
                return output;
            });
        } catch (...) {
            KillTimer(owner, Timer);
            cancelSelection();
            if (window) DestroyWindow(window);
            throw;
        }
        return true;
    }
    bool recognize(Image image) {
        return start([image = std::move(image)] { return image; });
    }
    void history(std::shared_ptr<const std::string> payload) {
        start([payload = std::move(payload)] {
            auto bitmap = clipboard::bitmap(*payload);
            if (!bitmap) throw std::runtime_error(u8"无法读取剪贴板中的图片。");
            return Frame::decode(*bitmap);
        });
    }
    // Snapshot only an image, even when history is disabled. Release the
    // system clipboard before decoding PNG data or starting the OCR engine.
    std::function<Image()> clipboardSource() const {
        clipboard::Lock lock(owner);
        if (!lock.opened) throw std::runtime_error(u8"剪贴板正忙，请重试。");
        if (HBITMAP bitmap = static_cast<HBITMAP>(GetClipboardData(CF_BITMAP))) {
            BITMAP info{};
            if (GetObjectW(bitmap, sizeof(info), &info)) {
                auto frame = Frame::allocate(info.bmWidth, info.bmHeight);
                auto format = frame->info();
                HDC dc = GetDC(nullptr);
                const int rows = dc ? GetDIBits(dc, bitmap, 0, frame->h, frame->bits, &format, DIB_RGB_COLORS) : 0;
                if (dc) ReleaseDC(nullptr, dc);
                if (rows == frame->h) {
                    for (size_t i = 3; i < frame->size(); i += 4) frame->bits[i] = 255;
                    return [frame] { return frame; };
                }
            }
        }
        if (HANDLE png = GetClipboardData(clipboard::pngFormat())) {
            const size_t size = GlobalSize(png);
            if (size && size <= 128 * 1024 * 1024) {
                auto bytes = std::make_shared<std::vector<BYTE>>(size);
                if (const void *data = GlobalLock(png)) {
                    memcpy(bytes->data(), data, size);
                    GlobalUnlock(png);
                    return [bytes] {
                        auto bitmap = clipboard::bitmap(bytes->data(), bytes->size(), true);
                        if (!bitmap) throw std::runtime_error(u8"无法读取剪贴板图片或超过 3200 万像素。");
                        return Frame::decode(*bitmap);
                    };
                }
            }
        }
        throw std::runtime_error(u8"当前剪贴板中没有可读取的图片。");
    }
    void currentClipboard() {
        if (!available()) return;
        try { start(clipboardSource()); }
        catch (const std::exception &e) {
            MessageBoxW(owner, ui::wide(e.what()).c_str(), L"剪贴板图片提取文字", MB_OK | MB_ICONWARNING);
        }
    }
    void file() {
        if (!available()) return;
        auto path = imagePath(owner, false);
        if (path.empty()) return;
        start([path = std::move(path)] {
            Gdiplus::Bitmap image(path.c_str());
            return Frame::decode(image);
        });
    }
    static LRESULT CALLBACK proc(HWND w, UINT m, WPARAM a, LPARAM b) {
        if (m == WM_NCCREATE)
            SetWindowLongPtrW(w, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(reinterpret_cast<CREATESTRUCTW *>(b)->lpCreateParams));
        auto *self = reinterpret_cast<Recognition *>(GetWindowLongPtrW(w, GWLP_USERDATA));
        if (!self) return DefWindowProcW(w, m, a, b);
        try {
            switch (m) {
            case WM_GETMINMAXINFO: {
                auto *mm = reinterpret_cast<MINMAXINFO *>(b);
                mm->ptMinTrackSize = {ui::px(w, 344), ui::px(w, 240)};
                return 0;
            }
            case WM_DPICHANGED: {
                RECT bounds = *reinterpret_cast<RECT *>(b);
                SetWindowPos(w, nullptr, bounds.left, bounds.top, width(bounds), height(bounds), SWP_NOZORDER);
                return 0;
            }
            case WM_SIZE:
                if (self->window && a != SIZE_MINIMIZED) self->layout();
                return 0;
            case WM_PAINT: {
                ui::Paint p(w);
                ui::background(p.dc, p.bounds, ui::palette().background);
                RECT header{ui::px(w, 16), 0, p.bounds.right - ui::px(w, 16), ui::px(w, 44)};
                ui::label(p.dc, w, self->status, header);
                return 0;
            }
            case WM_ERASEBKGND: return 1;
            case WM_DRAWITEM:
                ui::drawButton(reinterpret_cast<DRAWITEMSTRUCT *>(b));
                return TRUE;
            case WM_NOTIFY: {
                const auto *notice = reinterpret_cast<NMHDR *>(b);
                if (notice && notice->hwndFrom == self->editor && notice->code == EN_SELCHANGE && self->copy) {
                    const auto &range = reinterpret_cast<SELCHANGE *>(b)->chrg;
                    SetWindowTextW(self->copy, range.cpMin == range.cpMax ? L"复制全部" : L"复制选中");
                }
                return 0;
            }
            case WM_COMMAND:
                ui::command(b);
                return 0;
            case WM_CLOSE:
                if (self->edited() && MessageBoxW(w, L"关闭并丢弃修改后的文字？", L"提取文字",
                                                  MB_YESNO | MB_DEFBUTTON2 | MB_ICONQUESTION) != IDYES)
                    return 0;
                break;
            case WM_NCDESTROY:
                self->cancelled = true;
                self->editor = self->copy = self->draft = self->close = self->window = nullptr;
                self->status.clear();
                break;
            }
        } catch (...) {
            self->message(L"操作失败，请重试");
            return 0;
        }
        return DefWindowProcW(w, m, a, b);
    }
};
} // namespace screen
