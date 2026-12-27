#pragma once
#include "capture_ocr.h"

namespace screen {
// Selection data is independent of the frozen image. The capture window
// continues to draw the same image and annotations underneath the highlights.
struct CaptureText {
    std::unique_ptr<CbnOcrPage, decltype(&cbn_ocr_free)> page{nullptr, cbn_ocr_free};
    std::wstring unlocated;
    HWND copy = nullptr;
    bool active = false, dragging = false, selected = false;
    int w = 0, h = 0;
    double startX = 0, startY = 0;

    void load(Recognition::Output &&output) {
        const auto &lines = output.fragments;
        if (lines.empty() || std::any_of(lines.begin(), lines.end(), [](const auto &line) {
                return line.box.w <= 0 || line.box.h <= 0;
            })) {
            unlocated = std::move(output.text);
            return;
        }
        page.reset(cbn_ocr_new());
        for (const auto &line : lines) {
            const auto &b = line.box;
            auto text = ui::utf8(line.text);
            cbn_ocr_add(page.get(), text.c_str(), {double(b.x), double(b.y), double(b.w), double(b.h)}, nullptr, 0);
        }
        cbn_ocr_finish(page.get());
    }
    std::wstring text(bool selection) const {
        if (!page) return unlocated;
        std::unique_ptr<char, decltype(&cbn_free_string)> value(
            cbn_ocr_text(page.get(), selection), cbn_free_string);
        return value ? ui::wide(value.get()) : std::wstring();
    }
    void select(RECT image, POINT pt, unsigned action, bool start = false) {
        if (!page || IsRectEmpty(&image)) return;
        const auto x = double(pt.x - image.left) * w / width(image);
        const auto y = double(pt.y - image.top) * h / height(image);
        if (start) {
            startX = x;
            startY = y;
        }
        const bool hasText = cbn_ocr_select(page.get(), startX, startY, x, y, action) != 0;
        if (selected != hasText) SetWindowTextW(copy, hasText ? L"复制选中" : L"复制全部");
        selected = hasText;
        if (start) dragging = selected && !action;
    }
    void highlight(HDC dc, RECT image, RECT visible) const {
        if (!page || !selected) return;
        size_t count = 0;
        const auto *rects = cbn_ocr_highlights(page.get(), &count);
        const auto sx = float(width(image)) / w, sy = float(height(image)) / h;
        Gdiplus::Graphics graphics(dc);
        graphics.SetClip(Gdiplus::Rect(visible.left, visible.top, width(visible), height(visible)));
        Gdiplus::SolidBrush brush(ui::color(0x2486FF, 85));
        for (size_t i = 0; i < count; ++i) {
            const auto &r = rects[i];
            graphics.FillRectangle(&brush, image.left + float(r.x) * sx, image.top + float(r.y) * sy,
                                   float(r.width) * sx, float(r.height) * sy);
        }
    }
};
} // namespace screen
