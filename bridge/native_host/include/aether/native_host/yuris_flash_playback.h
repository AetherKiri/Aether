#pragma once

#include "aether/native_host/flash_session.h"
#include "engine_api.h"

#include <algorithm>
#include <array>
#include <charconv>
#include <filesystem>
#include <memory>
#include <string>
#include <string_view>
#include <utility>

namespace aether::native_host {

// The runtime playback thread owns this Ruffle session and its pixels.
class YurisFlashPlayback {
public:
    YurisFlashPlayback(std::filesystem::path game, std::filesystem::path bank,
                       std::string legacy, std::string font)
        : game_(std::move(game)), bank_(std::move(bank)),
          legacy_(std::move(legacy)), font_(std::move(font)) {}

    bool Open(std::string_view request) {
        Close();
        std::array<std::string_view, 6> fields{};
        for (size_t i = 0; i + 1 < fields.size(); ++i) {
            const auto tab = request.find('\t');
            if (tab == std::string_view::npos) return false;
            fields[i] = request.substr(0, tab);
            request.remove_prefix(tab + 1);
        }
        fields.back() = request;
        Rect rectangle{};
        if (fields[0].empty() || !Parse(fields[2], rectangle.x) || !Parse(fields[3], rectangle.y) ||
            !Parse(fields[4], rectangle.width) || !Parse(fields[5], rectangle.height)) return false;
        rectangle.width = std::max<int32_t>(1, rectangle.width);
        rectangle.height = std::max<int32_t>(1, rectangle.height);
        auto path = std::filesystem::u8path(fields[0]);
        if (path.is_relative()) path = game_ / path;
        session_.reset(aether_flash_session_create());
        if (!session_ || !aether_flash_session_open(session_.get(), path.c_str(), bank_.c_str(),
                                                    legacy_.c_str(), font_.c_str())) {
            session_.reset();
            return false;
        }
        rectangle_ = rectangle;
        ApplyPause();
        ++revision_;
        return true;
    }

    void Close() {
        if (session_) {
            session_.reset();
            ++revision_;
        }
        clip_paused_ = false;
    }

    void SetPaused(std::string_view request) {
        const auto tab = request.find('\t');
        if (tab == std::string_view::npos) return;
        clip_paused_ = request.substr(tab + 1) == "1";
        ApplyPause();
    }

    void SetGamePaused(bool paused) {
        game_paused_ = paused;
        ApplyPause();
    }

    bool Paused() const { return clip_paused_ || game_paused_; }
    aether_flash_session *Session() const { return session_.get(); }
    uint64_t Revision() const { return revision_; }

    bool Tick(double elapsed) {
        if (!session_ || Paused()) return true;
        if (!aether_flash_session_tick(session_.get(), elapsed)) return false;
        ++revision_;
        return true;
    }

    void Composite(uint8_t *frame, const engine_frame_desc_t &desc) const {
        aether_flash_frame movie{};
        const auto *source = aether_flash_session_frame(session_.get(), &movie);
        if (!source) return;
        const int64_t left = std::max<int64_t>(0, rectangle_.x);
        const int64_t top = std::max<int64_t>(0, rectangle_.y);
        const int64_t right = std::min<int64_t>(desc.width, int64_t(rectangle_.x) + rectangle_.width);
        const int64_t bottom = std::min<int64_t>(desc.height, int64_t(rectangle_.y) + rectangle_.height);
        for (int64_t y = top; y < bottom; ++y) {
            const size_t sy = uint64_t(y - rectangle_.y) * movie.height / rectangle_.height;
            for (int64_t x = left; x < right; ++x) {
                const size_t sx = uint64_t(x - rectangle_.x) * movie.width / rectangle_.width;
                const auto *s = source + sy * movie.stride_bytes + sx * 4;
                auto *d = frame + size_t(y) * desc.stride_bytes + size_t(x) * 4;
                for (int channel = 0; channel < 3; ++channel) {
                    d[channel] = uint8_t((s[channel] * s[3] + d[channel] * (255 - s[3])) / 255);
                }
                d[3] = 255;
            }
        }
    }

private:
    struct Rect {
        int32_t x;
        int32_t y;
        int32_t width;
        int32_t height;
    };

    static bool Parse(std::string_view text, int32_t &value) {
        if (text.empty()) return false;
        const auto end = text.data() + text.size();
        const auto result = std::from_chars(text.data(), end, value);
        return result.ec == std::errc{} && result.ptr == end;
    }

    void ApplyPause() const {
        aether_flash_session_set_paused(session_.get(), Paused());
    }

    std::filesystem::path game_;
    std::filesystem::path bank_;
    std::string legacy_;
    std::string font_;
    Rect rectangle_{};
    bool clip_paused_ = false;
    bool game_paused_ = false;
    uint64_t revision_ = 0;
    std::unique_ptr<aether_flash_session, decltype(&aether_flash_session_destroy)>
        session_{nullptr, aether_flash_session_destroy};
};

} // namespace aether::native_host
