#include "../src/reveal_geometry.h"
#include <cstdlib>
#include <iostream>
void check(bool ok) {
    if (!ok)
        std::abort();
}
int main() {
    check(reveal::displayMode(0) == reveal::DisplayMode::Edge);
    check(reveal::displayMode(1) == reveal::DisplayMode::Fixed);
    check(reveal::displayMode(99) == reveal::DisplayMode::Edge);
    check(reveal::edgeActive(reveal::DisplayMode::Edge, true));
    check(!reveal::edgeActive(reveal::DisplayMode::Edge, false));
    check(!reveal::edgeActive(reveal::DisplayMode::Fixed, true));
    check(!reveal::edgeActive(reveal::DisplayMode::Fixed, false));
    check(reveal::edgePosition(8) == 0 && reveal::edgePosition(99) == 0);
    check(reveal::fixedPosition(99) == 8);
    for (double scale : {1., 1.5, 2.}) {
        double left = -1920 * scale, top = -900 * scale, right = 0, bottom = 180 * scale;
        for (int i = 0; i < 8; ++i) {
            auto a = reveal::anchors[i];
            double x = left + (right - left) * a[0], y = top + (bottom - top) * a[1];
            check(reveal::contains(i, x, y, left, top, right, bottom, 240 * scale, 24 * scale));
            check(!reveal::contains(i, -960 * scale, -360 * scale, left, top, right, bottom, 240 * scale,
                                    24 * scale));
            check(!reveal::contains(i, left - 1, y, left, top, right, bottom, 240 * scale, 24 * scale));
            double ox = reveal::origin(left, right, 404 * scale, a[0]);
            double oy = reveal::origin(top, bottom, 600 * scale, a[1]);
            check(ox >= left && ox + 404 * scale <= right);
            check(oy >= top && oy + 600 * scale <= bottom);
            for (int other = 0; other < 8; ++other) {
                auto b = reveal::anchors[other];
                check(reveal::contains(i, left + (right - left) * b[0], top + (bottom - top) * b[1], left,
                                       top, right, bottom, 240 * scale, 24 * scale) == (i == other));
            }
        }
    }
    for (int position = 0; position < 9; ++position) {
        check(reveal::fixedPosition(position) == position);
        const auto &anchor = reveal::anchors[position];
        for (double scale : {1., 1.5, 2.}) {
            double left = -1000 * scale, top = 50 * scale;
            double width = 300 * scale, height = 200 * scale;
            double panelWidth = 284 * scale, panelHeight = 184 * scale;
            double x = reveal::origin(left, left + width, panelWidth, anchor[0]);
            double y = reveal::origin(top, top + height, panelHeight, anchor[1]);
            check(x >= left && x + panelWidth <= left + width);
            check(y >= top && y + panelHeight <= top + height);
            if (position == 8) {
                check(x + panelWidth / 2 == left + width / 2);
                check(y + panelHeight / 2 == top + height / 2);
            }
        }
    }
    check(!reveal::contains(8, 500, 400, 0, 0, 1000, 800, 240, 24));
    // Corners accept either adjacent edge, but not the interior of a large square.
    check(reveal::contains(4, 100, 10, 0, 0, 1000, 800, 240, 24));
    check(reveal::contains(4, 10, 100, 0, 0, 1000, 800, 240, 24));
    check(!reveal::contains(4, 100, 100, 0, 0, 1000, 800, 240, 24));
    std::cout << "PASS: exclusive modes, nine positions, negative screen origins, 100/150/200% DPI, bounds and corner hit "
                 "regions\n";
}
