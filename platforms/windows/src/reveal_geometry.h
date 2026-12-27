#pragma once
#include <cmath>

namespace reveal {
// Stable persisted order matches macOS; coordinates start at the top left.
inline constexpr double anchors[9][2] = {{.5, 0}, {.5, 1}, {0, .5}, {1, .5}, {0, 0}, {1, 0}, {0, 1}, {1, 1}, {.5, .5}};
enum class DisplayMode { Edge, Fixed };
inline DisplayMode displayMode(unsigned int value) {
    return value == 1 ? DisplayMode::Fixed : DisplayMode::Edge;
}
inline bool edgeActive(DisplayMode mode, bool enabled) {
    return mode == DisplayMode::Edge && enabled;
}
inline int edgePosition(unsigned int value) { return value < 8 ? static_cast<int>(value) : 0; }
inline int fixedPosition(unsigned int value) { return value < 9 ? static_cast<int>(value) : 8; }
inline bool contains(int position, double px, double py, double left, double top, double right, double bottom,
                     double span, double depth) {
    if (position < 0 || position >= 8 || px < left || px > right || py < top || py > bottom)
        return false;
    const auto &a = anchors[position];
    double x = left + (right - left) * a[0], y = top + (bottom - top) * a[1];
    return (a[1] != .5 && std::abs(px - x) <= span / 2 && std::abs(py - y) <= depth) ||
           (a[0] != .5 && std::abs(py - y) <= span / 2 && std::abs(px - x) <= depth);
}
inline double origin(double minimum, double maximum, double size, double anchor) {
    return minimum + (maximum - minimum - size) * anchor;
}
} // namespace reveal
