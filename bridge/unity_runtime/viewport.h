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

    Viewport fitGame(Viewport safe, double aspect, double scale, bool phone) const {
        // In landscape the home indicator overlays the game. Keep the
        // horizontal cutout insets and the normal safe area for controls.
        if (phone && width > height && safe.y == y) safe.height = height;
        return safe.fit(aspect, scale);
    }

    // Keep the full, pixel-aligned touch area. A separate Metal drawable
    // scale bounds the cost of every full-screen pass on high-density phones.
    double drawableScale(double scale, bool phone, bool fullHD = false) const {
        if (!phone || !(width > height && height > 0)) return scale;
        // Older players multiply by a float then truncate. Round the scale
        // up by one float step so the chosen height is never one pixel short.
        const float lines = fullHD ? 1080.0f : 900.0f;
        const double target = std::nextafter(lines / static_cast<float>(height), lines + 1);
        return std::min(scale, target);
    }

    bool normalize(double &px, double &py) const {
        if (width <= 0 || height <= 0) return false;
        px = (px - x) / width;
        py = (py - y) / height;
        return px >= 0 && px < 1 && py >= 0 && py < 1;
    }
};
} // namespace aether::unity
