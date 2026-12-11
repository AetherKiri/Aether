#pragma once

#include <deque>
#include <mutex>
#include <string>
#include <string_view>
#include <utility>

namespace aether::krkr2_runtime {

// The legacy VM has one active title. Its console may also log from workers,
// so keep this lock independent of the engine registry and the UI thread.
class [[gnu::visibility("hidden")]] FlutterAndroidAlerts {
public:
    FlutterAndroidAlerts(const FlutterAndroidAlerts &) = delete;
    FlutterAndroidAlerts &operator=(const FlutterAndroidAlerts &) = delete;

    FlutterAndroidAlerts() {
        std::lock_guard guard(mutex_);
        if (!owner_) owner_ = this;
    }

    ~FlutterAndroidAlerts() { StopCapture(); }

    // Terminal playback keeps pending notices readable after the VM is gone.
    void StopCapture() {
        std::lock_guard guard(mutex_);
        if (owner_ == this) owner_ = nullptr;
    }

    static void Capture(std::string_view payload) {
        constexpr std::string_view console = "[TVP Console] ";
        constexpr std::string_view marker = "[ALERT_DIALOG] ";
        if (payload.substr(0, console.size()) != console) return;
        payload.remove_prefix(console.size());
        const auto first = payload.find_first_not_of(' ');
        if (first == payload.npos || payload.substr(first, marker.size()) != marker) return;
        std::lock_guard guard(mutex_);
        if (!owner_) return;
        auto &pending = owner_->pending_;
        // Match the existing engine platform-request backlog limit.
        if (pending.size() == 256) pending.pop_front();
        pending.emplace_back(payload.substr(first + marker.size()));
    }

    bool Take(std::string &argument) {
        std::lock_guard guard(mutex_);
        if (pending_.empty()) return false;
        argument = std::move(pending_.front());
        pending_.pop_front();
        return true;
    }

private:
    static inline std::mutex mutex_;
    static inline FlutterAndroidAlerts *owner_ = nullptr;
    std::deque<std::string> pending_;
};

} // namespace aether::krkr2_runtime
