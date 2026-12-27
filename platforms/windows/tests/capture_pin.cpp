// Exercise physical pin geometry and high-resolution wheel handling without
// requiring an interactive Windows desktop.
#ifdef _WIN32
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
struct RECT { long left, top, right, bottom; };
struct POINT { long x, y; };
constexpr int WHEEL_DELTA = 120;
#endif
#include "../src/capture_pin_view.h"
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <cassert>
#include <iostream>

int main() {
    using namespace screen::pin_view;
    const RECT monitor{-3840, -540, 0, 1620};
    // Full-screen, near-full-screen, bottom-edge and tiny selections must
    // not shrink to the work area, recenter or lose an odd pixel.
    for (RECT r : {monitor, RECT{-3701, -539, -2, 1618}, RECT{-3500, 1519, 0, 1620}, RECT{-3, -3, -1, 0}}) {
        const int w = int(r.right - r.left), h = int(r.bottom - r.top);
        const double scale = fitScale(w, h, monitor);
        const auto pin = place(w, h, scale, r, {r.left, r.top}, &monitor);
        assert(scale == 1 && pin.left == r.left && pin.top == r.top && pin.right == r.right && pin.bottom == r.bottom);
    }
    const RECT anchor{-802, 1000, -2, 1240};
    const double fit = fitScale(800, 8640, monitor);
    const auto tall = place(800, 8640, fit, anchor, {anchor.left, anchor.top}, &monitor);
    assert(fit == .25 && tall.top == monitor.top && tall.bottom == monitor.bottom && tall.left == anchor.left);
    assert(tall.right - tall.left == 200);
    assert(fitScale(7680, 1200, monitor) == .5);
    const POINT cursor{-759, 1451};
    const auto original = place(800, 8640, 1., tall, cursor);
    assert(original.right - original.left == 800 && original.bottom - original.top == 8640);
    assert(cursor.x - original.left == (cursor.x - tall.left) * 4);
    assert(cursor.y - original.top == (cursor.y - tall.top) * 4);
    const auto restored = place(800, 8640, fit, original, cursor, &monitor);
    assert(restored.left == tall.left && restored.top == tall.top);
    const double zoom = zoomScale(800, 240, 1., WHEEL_DELTA);
    assert(zoom > 1. && std::abs(zoomScale(800, 240, zoom, -WHEEL_DELTA) - 1.) < .00001);
    assert(zoomScale(800, 240, 1., 32000) == 8.);
    assert(zoomScale(8000, 4000, 1., 32000) == 1.);
    for (int x = 0; x < 800; ++x) {
        POINT p{anchor.left + x, anchor.top + x % 240};
        auto scaled = place(800, 240, zoom, anchor, p);
        assert(std::abs((p.x - scaled.left) - x * zoom) <= .500001);
        assert(std::abs((p.y - scaled.top) - (x % 240) * zoom) <= .500001);
    }
    int remainder = 0;
    assert(wheelOpacity(100, -30, remainder) == 100 && remainder == -30);
    assert(wheelOpacity(100, -90, remainder) == 95 && remainder == 0);
    assert(wheelOpacity(95, -240, remainder) == 85 && remainder == 0);
    assert(wheelOpacity(85, 120, remainder) == 90);
    assert(wheelOpacity(90, 480, remainder) == 100);
    assert(wheelOpacity(10, -120, remainder) == 10);
    assert(alpha(100) == 255 && alpha(95) == 242 && alpha(50) == 128 && alpha(10) == 26);
    std::cout << "Pin placement, fit, cursor zoom, original size and opacity passed\n";
}
