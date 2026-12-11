#pragma once

#include "aether/native_host/platform_requests.h"

#include <optional>
#include <string_view>

namespace aether::native_host {

struct RuntimeLabel {
    std::string text;
    double x, y, width, height;
    int font_size;
    uint32_t color;
    int64_t visible_characters = -1;
};

struct RuntimeSprite {
    std::string path;
    double x, y;
    uint32_t frames;
    uint32_t frame;
};

struct RuntimeOverlay {
    static constexpr int width = 1280;
    static constexpr int height = 720;
    std::vector<RuntimeLabel> labels;
    std::optional<RuntimeSprite> sprite;
};

class MinoriPresentation {
public:
    bool Handle(const PlatformRequest &request);
    void Tick(uint32_t elapsed_ms);
    std::optional<RuntimeOverlay> TakeOverlay();
    static std::vector<std::string> Choices(std::string_view argument);

private:
    std::string speaker_;
    std::string dialog_;
    std::vector<uint32_t> schedule_;
    uint32_t reveal_duration_ = 0;
    uint32_t reveal_step_ = 0;
    uint32_t reveal_ms_ = 0;
    int64_t visible_ = -1;
    std::vector<RuntimeLabel> save_labels_;
    std::optional<RuntimeSprite> sprite_;
    uint32_t sprite_interval_ = 1;
    uint64_t sprite_ms_ = 0;
    bool dirty_ = false;
};

} // namespace aether::native_host
