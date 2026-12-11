#include "aether/native_host/minori_presentation.h"

#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <locale>
#include <sstream>

namespace aether::native_host {
namespace {

constexpr uint32_t kWhite = 0xffffffff;
constexpr uint32_t kSaveText = 0xff47333d;

template<size_t Count>
bool Fields(std::string_view value, std::array<std::string_view, Count> &fields) {
    for (size_t i = 0; i + 1 < Count; ++i) {
        const auto end = value.find('\t');
        if (end == std::string_view::npos) return false;
        fields[i] = value.substr(0, end);
        value.remove_prefix(end + 1);
    }
    fields.back() = value;
    return true;
}

template<typename Function>
void SplitNonempty(std::string_view value, char separator, Function function) {
    while (!value.empty()) {
        const auto end = value.find(separator);
        if (end != 0) function(value.substr(0, end));
        if (end == std::string_view::npos) return;
        value.remove_prefix(end + 1);
    }
}

int Integer(std::string_view value, int fallback = 0) {
    if (value.empty()) return fallback;
    int number = 0;
    const auto end = value.data() + value.size();
    const auto parsed = std::from_chars(value.data(), end, number);
    return parsed.ec == std::errc{} && parsed.ptr == end ? number : fallback;
}

double Coordinate(std::string_view value) {
    std::istringstream input{std::string(value)};
    input.imbue(std::locale::classic());
    double number = 0;
    return (input >> number) && input.eof() && std::isfinite(number) ? number : 0;
}

} // namespace

bool MinoriPresentation::Handle(const PlatformRequest &request) {
    if (request.operation == "minori_message") {
        speaker_.clear();
        dialog_.clear();
        schedule_.clear();
        reveal_ms_ = reveal_step_ = reveal_duration_ = 0;
        visible_ = -1;
        std::array<std::string_view, 4> fields;
        if (Fields(request.argument, fields)) {
            speaker_ = fields[0];
            dialog_ = fields[1];
            reveal_duration_ = std::max(0, Integer(fields[2]));
            visible_ = reveal_duration_ ? 0 : -1;
            SplitNonempty(fields[3], ',', [&](std::string_view step) {
                schedule_.push_back(static_cast<uint32_t>(std::max(0, Integer(step))));
            });
        }
    } else if (request.operation == "minori_message_reveal") {
        visible_ = -1;
    } else if (request.operation == "minori_save_slots") {
        save_labels_.clear();
        SplitNonempty(request.argument, '\n', [&](std::string_view row) {
            std::array<std::string_view, 6> fields;
            if (!Fields(row, fields)) return;
            const int slot = Integer(fields[0], -1);
            if (slot < 0 || slot >= 10) return;
            const double width = Coordinate(fields[3]), height = Coordinate(fields[4]);
            if (width <= 0 || height <= 0) return;
            save_labels_.push_back({
                "Slot " + std::to_string(slot + 1) + "\n" + std::string(fields[5]),
                Coordinate(fields[1]), Coordinate(fields[2]), width, height, 18, kSaveText});
        });
    } else if (request.operation == "presentation_sprite") {
        std::array<std::string_view, 7> fields;
        if (!Fields(request.argument, fields)) return true;
        sprite_.reset();
        sprite_ms_ = 0;
        if (fields[6] == "1" && !fields[1].empty()) {
            sprite_interval_ = std::max(1, Integer(fields[3]));
            sprite_ = RuntimeSprite{std::string(fields[1]), Coordinate(fields[4]), Coordinate(fields[5]),
                                    static_cast<uint32_t>(std::max(1, Integer(fields[2]))), 0};
        }
    } else {
        return false;
    }
    dirty_ = true;
    return true;
}

void MinoriPresentation::Tick(uint32_t elapsed_ms) {
    constexpr uint32_t kRevealStepMs = 100;
    if (visible_ >= 0) {
        if (reveal_step_ == 0) {
            reveal_step_ = 1;
        } else {
            const uint64_t elapsed = static_cast<uint64_t>(reveal_ms_) + elapsed_ms;
            reveal_step_ += std::min<uint64_t>(elapsed / kRevealStepMs, reveal_duration_ - reveal_step_);
            reveal_ms_ = elapsed % kRevealStepMs;
        }
        int64_t visible = -1;
        if (reveal_step_ < reveal_duration_) {
            visible = 0;
            for (const auto step : schedule_) {
                if (step > reveal_step_) break;
                ++visible;
            }
        }
        dirty_ |= visible != visible_;
        visible_ = visible;
    }
    if (sprite_) {
        sprite_ms_ += elapsed_ms;
        const uint32_t frame = (sprite_ms_ / sprite_interval_) % sprite_->frames;
        dirty_ |= frame != sprite_->frame;
        sprite_->frame = frame;
    }
}

std::optional<RuntimeOverlay> MinoriPresentation::TakeOverlay() {
    if (!dirty_) return std::nullopt;
    dirty_ = false;
    RuntimeOverlay overlay{save_labels_, sprite_};
    if (!dialog_.empty()) {
        const bool has_speaker = !speaker_.empty();
        if (has_speaker) overlay.labels.push_back({speaker_, 120, 552, 1040, 38, 26, kWhite});
        overlay.labels.push_back({dialog_, 120, has_speaker ? 590.0 : 552.0, 1040,
                                  has_speaker ? 130.0 : 168.0, 26, kWhite, visible_});
    }
    return overlay;
}

std::vector<std::string> MinoriPresentation::Choices(std::string_view argument) {
    std::vector<std::string> choices;
    SplitNonempty(argument, '\n', [&](std::string_view choice) { choices.emplace_back(choice); });
    if (choices.size() > 4) choices.clear();
    return choices;
}

} // namespace aether::native_host
