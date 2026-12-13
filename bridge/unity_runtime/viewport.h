#pragma once
#include <algorithm>
#include <cmath>

namespace aether::unity {
// All positions are in the host window's coordinate space. Round in pixels
// so the Unity view and its Metal drawable agree at fractional point sizes.
struct Viewport {
    double x, y, width, height;

    Viewport fit(double aspect, double scale) const {
        if (!(width > 0 && height > 0 && aspect > 0 && scale > 0)) return *this;
        const double w = std::min(width, height * aspect);
        const double h = std::min(height, width / aspect);
        auto snap = [scale](double v) { return std::round(v * scale) / scale; };
        return {snap(x + (width - w) / 2), snap(y + (height - h) / 2), snap(w), snap(h)};
    }

    bool normalize(double &px, double &py) const {
        if (width <= 0 || height <= 0) return false;
        px = (px - x) / width;
        py = (py - y) / height;
        return px >= 0 && px < 1 && py >= 0 && py < 1;
    }
};
} // namespace aether::unity
