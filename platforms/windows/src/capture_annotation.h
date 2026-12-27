#pragma once
#include "capture_image.h"
#include <cmath>
#include <optional>

namespace screen {
// Preview and export share the same drawing commands in original image pixels.
struct Annotations {
    enum Tool { RectangleTool, Oval, Line, Arrow, Pencil, Marker, Mosaic, Eraser, Write, Tick, Cross, Number };
    inline static constexpr const wchar_t *labels[] = {
        L"矩形", L"椭圆", L"直线", L"箭头", L"画笔", L"荧光笔", L"马赛克", L"橡皮擦", L"文字", L"对勾", L"叉号", L"序号"};
    inline static constexpr const wchar_t *colors[] = {L"红色", L"蓝色", L"绿色", L"橙色", L"黄色", L"紫色", L"黑色", L"白色"};
    inline static constexpr uint32_t palette[] = {0xe0212e, 0x0863e8, 0x008a52, 0xe86105, 0xffd61a, 0xa152f2, 0x000000, 0xffffff};
    struct Mark {
        Tool tool;
        int color;
        Gdiplus::PointF from, to;
        std::wstring text;
        float weight;
        std::vector<Gdiplus::PointF> points;
        bool freehand() const { return tool == Pencil || tool == Marker || tool == Eraser; }
    };
    bool active = false;
    Tool tool = Write;
    int color = 0, otherColor = 4;
    float unit = 1, weight = 1;
    std::vector<Mark> marks, future;
    mutable std::map<int, Image> tiles;
    std::optional<Mark> pending;

    static Gdiplus::PointF pixel(POINT p, RECT target, const Frame &image) {
        return {std::clamp(float(p.x - target.left) / width(target), 0.f, 1.f) * image.w,
                std::clamp(float(p.y - target.top) / height(target), 0.f, 1.f) * image.h};
    }
    void begin(Gdiplus::PointF pt) {
        pending = Mark{tool, color, pt, pt, {}, weight, {}};
        if (tool == Tick || tool == Cross) commit();
        else if (tool == Number) {
            pending->text = std::to_wstring(1 + std::count_if(marks.begin(), marks.end(),
                                              [](const Mark &mark) { return mark.tool == Number; }));
            commit();
        }
    }
    void extend(Gdiplus::PointF p) {
        auto &m = *pending;
        if (m.freehand() && !m.to.Equals(p)) m.points.push_back(p);
        m.to = p;
    }
    void undo(bool redo = false) {
        auto &from = redo ? future : marks;
        auto &to = redo ? marks : future;
        if (from.empty()) return;
        to.push_back(std::move(from.back()));
        from.pop_back();
    }
    void commit() {
        if (!pending) return;
        auto &m = *pending;
        const float dx = std::abs(m.to.X - m.from.X), dy = std::abs(m.to.Y - m.from.Y);
        const bool valid = m.tool == Number || m.tool == Tick || m.tool == Cross ||
                           (m.tool == Write ? m.text.find_first_not_of(L" \t\r\n") != std::wstring::npos :
                           !m.points.empty() || ((m.tool == Arrow || m.tool == Line || m.freehand()) ?
                           std::hypot(dx, dy) : std::min(dx, dy)) >= 1.f);
        if (valid) {
            marks.push_back(std::move(m));
            future.clear();
        }
        pending.reset();
    }
    // A low-resolution cache per tile size is shared by all mosaic annotations.
    const Frame &mosaic(const Frame &image, int block) const {
        auto &cached = tiles[block];
        if (!cached) {
            auto tile = Frame::allocate(std::max(1, image.w / block), std::max(1, image.h / block));
            for (int y = 0; y < tile->h; ++y) {
                const int top = int(int64_t(y) * image.h / tile->h);
                const int bottom = int(int64_t(y + 1) * image.h / tile->h);
                for (int x = 0; x < tile->w; ++x) {
                    const int left = int(int64_t(x) * image.w / tile->w);
                    const int right = int(int64_t(x + 1) * image.w / tile->w);
                    int sum[3]{};
                    for (int j = top; j < bottom; ++j) {
                        const auto *row = image.pixels() + size_t(j) * image.w * 4;
                        for (int i = left; i < right; ++i)
                            for (int k = 0; k < 3; ++k) sum[k] += row[i * 4 + k];
                    }
                    auto dst = tile->bits + (size_t(y) * tile->w + x) * 4;
                    for (int k = 0; k < 3; ++k) dst[k] = BYTE(sum[k] / ((bottom - top) * (right - left)));
                    dst[3] = 255;
                }
            }
            cached = std::move(tile);
        }
        return *cached;
    }

    void draw(Gdiplus::Graphics &g, const Frame &image) const {
        using namespace Gdiplus;
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
        g.SetClip(Rect(0, 0, image.w, image.h), CombineModeIntersect);
        auto render = [&](const Mark &m) {
            const float unit = this->unit * m.weight;
            const auto ink = ui::color(palette[m.color]);
            Pen pen(m.tool == Marker ? Color(94, ink.GetR(), ink.GetG(), ink.GetB()) : ink,
                    (m.tool == Marker ? 15.f : m.tool == Eraser ? 18.f : 2.5f) * unit);
            pen.SetLineJoin(LineJoinRound);
            pen.SetStartCap(LineCapRound);
            pen.SetEndCap(LineCapRound);
            const auto a = m.from, b = m.to;
            const float dx = b.X - a.X, dy = b.Y - a.Y;
            const RectF box(std::min(a.X, b.X), std::min(a.Y, b.Y), std::abs(dx), std::abs(dy));
            if (m.tool == Mosaic || m.tool == Eraser) {
                const auto &src = m.tool == Mosaic ? mosaic(image, std::max(6, int(12 * unit))) : image;
                Bitmap original(src.w, src.h, src.w * 4, PixelFormat32bppARGB, const_cast<BYTE *>(src.pixels()));
                const auto saved = g.Save();
                if (m.tool == Mosaic) {
                    g.SetClip(box, CombineModeIntersect);
                    g.SetInterpolationMode(InterpolationModeNearestNeighbor);
                    g.SetPixelOffsetMode(PixelOffsetModeHalf);
                } else {
                    GraphicsPath path;
                    auto prev = a;
                    for (const auto &pt : m.points) { path.AddLine(prev, pt); prev = pt; }
                    if (!prev.Equals(b)) path.AddLine(prev, b);
                    if (path.Widen(&pen) != Ok) { g.Restore(saved); return; }
                    g.SetClip(&path, CombineModeIntersect);
                }
                const auto result = g.DrawImage(&original, 0, 0, image.w, image.h);
                g.Restore(saved);
                if (result != Ok) throw std::runtime_error(u8"无法绘制标注。");
            } else if (m.freehand() || m.tool == Line) {
                GraphicsPath path;
                auto prev = a;
                for (const auto &pt : m.points) { path.AddLine(prev, pt); prev = pt; }
                if (!prev.Equals(b)) path.AddLine(prev, b);
                if (path.GetPointCount() > 1) g.DrawPath(&pen, &path);
            } else if (m.tool == RectangleTool) {
                g.DrawRectangle(&pen, box);
            } else if (m.tool == Oval) {
                g.DrawEllipse(&pen, box);
            } else if (m.tool == Tick || m.tool == Cross) {
                const float d = std::min({24 * unit, float(image.w), float(image.h)});
                const float x = std::clamp(a.X - d / 2, 0.f, image.w - d);
                const float y = std::clamp(a.Y - d / 2, 0.f, image.h - d);
                auto point = [&](float u, float v) { return PointF(x + d * u, y + d * v); };
                if (m.tool == Tick) {
                    const PointF points[] = {point(.10f, .51f), point(.39f, .80f), point(.90f, .18f)};
                    g.DrawLines(&pen, points, 3);
                } else {
                    g.DrawLine(&pen, point(.18f, .18f), point(.82f, .82f));
                    g.DrawLine(&pen, point(.18f, .82f), point(.82f, .18f));
                }
            } else if (m.tool == Arrow) {
                g.DrawLine(&pen, a, b);
                const float angle = std::atan2(dy, dx), length = std::min(13 * unit, std::hypot(dx, dy) * .45f);
                for (auto side : {angle - .48f, angle + .48f})
                    g.DrawLine(&pen, b.X, b.Y, b.X - length * std::cos(side), b.Y - length * std::sin(side));
            } else {
                const bool badge = m.tool == Number;
                const float pad = 4 * unit;
                FontFamily chinese(L"Microsoft YaHei UI");
                Font font(chinese.IsAvailable() ? &chinese : FontFamily::GenericSansSerif(),
                          (badge ? 14.f : 17.f) * unit, FontStyleBold, UnitPixel);
                RectF limit(0, 0, std::max(1.f, image.w - 2 * pad), float(image.h)), size;
                StringFormat format;
                format.SetAlignment(StringAlignmentCenter);
                format.SetLineAlignment(StringAlignmentCenter);
                g.MeasureString(m.text.c_str(), -1, &font, limit, &format, &size);
                const float d = std::max(24 * unit, size.Width + 2 * pad);
                const float w = badge ? d : std::min(float(image.w), std::ceil(size.Width) + 2 * pad);
                const float h = badge ? d : std::ceil(size.Height) + 2 * pad;
                RectF rect(std::max(0.f, std::min(a.X - (badge ? d / 2 : 0), image.w - w)),
                           std::max(0.f, std::min(a.Y - (badge ? d / 2 : 0), image.h - h)), w, h);
                SolidBrush bg(badge ? ink : Color(240, 255, 255, 255));
                SolidBrush fg(badge ? Color(Color::White) : ink);
                if (badge) g.FillEllipse(&bg, rect);
                g.DrawString(m.text.c_str(), -1, &font, rect, &format, &fg);
            }
        };
        for (const auto &mark : marks) render(mark);
        if (pending && pending->tool != Write) render(*pending);
    }
    void preview(HDC dc, RECT target, const Frame &image) const {
        if (marks.empty() && !pending) return;
        Gdiplus::Graphics g(dc);
        g.TranslateTransform(float(target.left), float(target.top));
        g.ScaleTransform(float(width(target)) / image.w, float(height(target)) / image.h);
        draw(g, image);
    }
    Image output(const Image &image) const {
        if (marks.empty()) return image;
        auto result = image->crop({0, 0, image->w, image->h});
        Gdiplus::Bitmap bitmap(result->w, result->h, result->w * 4, PixelFormat32bppARGB, result->bits);
        Gdiplus::Graphics g(&bitmap);
        draw(g, *image);
        if (g.GetLastStatus() != Gdiplus::Ok) throw std::runtime_error(u8"无法合成标注图片。");
        return result;
    }
};
} // namespace screen
