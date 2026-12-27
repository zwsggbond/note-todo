#pragma once
#include <algorithm>
#include <cmath>

namespace screen::pin_view {
// All rectangles are in physical desktop pixels, including negative monitor
// origins. Only the explicit Fit command needs to move an already visible pin.
inline double fitScale(int w, int h, RECT monitor) {
    return std::min({1., double(monitor.right - monitor.left) / w, double(monitor.bottom - monitor.top) / h});
}
inline RECT place(int w, int h, double scale, RECT previous, POINT pivot, const RECT *limit = nullptr) {
    const int cx = std::max(1, int(std::lround(w * scale)));
    const int cy = std::max(1, int(std::lround(h * scale)));
    // Anchor with the rounded dimensions, so even tiny images do not drift.
    auto x = pivot.x - std::lround(double(pivot.x - previous.left) * cx / (previous.right - previous.left));
    auto y = pivot.y - std::lround(double(pivot.y - previous.top) * cy / (previous.bottom - previous.top));
    if (limit) {
        x = std::clamp(x, limit->left, limit->right - cx);
        y = std::clamp(y, limit->top, limit->bottom - cy);
    }
    return {x, y, x + cx, y + cy};
}
inline double zoomScale(int w, int h, double scale, int delta) {
    const double longest = std::max(w, h);
    // Bound the layered surface independently of the source image budget.
    const double maximum = std::max(1., std::min({8., 30000. / longest, std::sqrt(32'000'000. / w / h)}));
    const double minimum = std::min(1., 32. / longest);
    return std::clamp(scale * std::pow(1.15, double(delta) / WHEEL_DELTA), minimum, maximum);
}
inline int wheelOpacity(int opacity, int delta, int &remainder) {
    remainder += delta;
    const int steps = remainder / WHEEL_DELTA;
    remainder %= WHEEL_DELTA;
    return std::clamp(opacity + steps * 5, 10, 100);
}
inline int alpha(int opacity) { return (opacity * 255 + 50) / 100; }
} // namespace screen::pin_view
