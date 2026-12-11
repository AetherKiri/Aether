#pragma once

#import <AppKit/AppKit.h>

#include <cstdint>
#include <deque>
#include <optional>
#include <utility>

// AppKit records wheel events on the main thread. Flutter's subsequent hit test
// determines which of them actually target the game.
class AetherWheelEvents {
public:
    void record(NSEvent *event) {
        // Match Godot's macOS scrollWheel: factor for phase-less mouse wheels.
        ignoreMomentum_ = false;
        const double units = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.03 : 1.0) * 0.3;
        const auto timestamp = static_cast<int64_t>(event.timestamp * 1000000.0);
        events_.emplace_back(timestamp, units);
        if (events_.size() > 256) events_.pop_front();
    }

    double consume(int64_t timestamp, double fallbackPixels) {
        while (!events_.empty() && events_.front().first < timestamp) events_.pop_front();
        if (!events_.empty() && events_.front().first == timestamp) {
            const double units = events_.front().second;
            events_.pop_front();
            return units;
        }
        // Synthetic Flutter events lack an NSEvent. One ordinary AppKit line
        // corresponds to 40 logical pixels in the macOS embedder.
        return fallbackPixels / 40.0 * 0.3;
    }

    void interruptMomentum() { ignoreMomentum_ = true; }
    void cancelPan() { needsPanStart_ = true; }

    std::optional<NSPoint> pan(NSEvent *event) {
        if (event.phase == NSEventPhaseBegan || event.phase == NSEventPhaseMayBegin) needsPanStart_ = false;
        if (needsPanStart_) return std::nullopt;
        if (event.momentumPhase != NSEventPhaseNone) {
            if (ignoreMomentum_) return std::nullopt;
        } else {
            ignoreMomentum_ = false;
        }
        if (event.phase == NSEventPhaseCancelled) cancelPan();
        // Godot's InputEventPanGesture stores both axes in a single-precision Vector2.
        const double scale = event.hasPreciseScrollingDeltas ? 0.03 : 1.0;
        return NSMakePoint(static_cast<float>(event.scrollingDeltaX * scale),
                           static_cast<float>(event.scrollingDeltaY * scale));
    }

private:
    std::deque<std::pair<int64_t, double>> events_;
    bool needsPanStart_ = true;
    bool ignoreMomentum_ = false;
};
