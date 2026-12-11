#include "aether/native_host/xsystem_modifier.h"

#include <charconv>
#include <cstdint>
#include <string>

#include <nlohmann/json.hpp>

namespace aether::native_host {
namespace {
using Json = nlohmann::json;
constexpr uint32_t max_state_bytes = 4 * 1024 * 1024;
constexpr size_t max_action_bytes = 16 * 1024;

bool Option(engine_handle_t engine, const char *key, const char *value) {
    engine_option_t option{};
    option.key_utf8 = key;
    option.value_utf8 = value;
    return engine_set_option(engine, &option) == ENGINE_RESULT_OK;
}

// A null value indicates the provider is still starting. A discarded value
// indicates the provider returned an error or an invalid snapshot.
Json ReadState(engine_handle_t engine, std::string &buffer) {
    for (uint32_t size = 16 * 1024; size <= max_state_bytes; size *= 4) {
        buffer.resize(size);
        uint32_t written = 0;
        const auto status = engine_get_plugin_debug_info(engine, buffer.data(), size, &written);
        if (status == ENGINE_RESULT_INVALID_STATE) return nullptr;
        if (status == ENGINE_RESULT_INVALID_ARGUMENT && written == size - 1) continue;
        if (status != ENGINE_RESULT_OK || written >= size || buffer[written] != '\0') break;

        buffer.resize(written);
        bool too_deep = false;
        auto state = Json::parse(buffer, [&](int depth, Json::parse_event_t, Json &) {
            if (depth <= 24) return true;
            too_deep = true;
            return false;
        }, false);
        if (state.is_object() && !too_deep) return state;
        break;
    }
    return Json::value_t::discarded;
}

bool ProfileId(std::string_view profile) {
    return !profile.empty() && profile.size() <= 64 &&
        profile.find_first_not_of("abcdefghijklmnopqrstuvwxyz0123456789_-") == std::string_view::npos;
}

bool LockMask(std::string_view value) {
    if (value.empty() || value.size() > 10) return false;
    int32_t mask = 0;
    const auto end = value.data() + value.size();
    const auto parsed = std::from_chars(value.data(), end, mask);
    return parsed.ec == std::errc{} && parsed.ptr == end && mask >= 0;
}
}

bool XSystemModifier::Perform(engine_handle_t engine, std::string_view runtime, bool ready, const char *operation,
                             const char *payload, const char *profile, const char **state_json) {
    if (state_json) *state_json = nullptr;
    state_.clear();
    if (!engine || !operation || (runtime != "xsystem4" && runtime != "xsystem35")) return false;
    const std::string_view action(operation);
    try {
        if (action == "close") {
            const bool closed = !reporting_ || Option(engine, "modifier_state", "0");
            if (closed) reporting_ = false;
            requested_ = false;
            return closed;
        }
        if (action == "open") requested_ = true;
        if (!requested_) return false;

        if (action == "open" || action == "read") {
            if (!ready) return true;
            if (!reporting_) reporting_ = Option(engine, "modifier_state", "1");
            if (!reporting_) return false;
            const auto state = ReadState(engine, state_);
            if (state.is_object() && state_json) *state_json = state_.c_str();
            return action == "open" || !state.is_discarded();
        }

        if (!ready || !reporting_ || !payload) return false;
        const std::string_view value(payload);
        if (action == "action") {
            return !value.empty() && value.size() <= max_action_bytes && Option(engine, "modifier_action", payload);
        }
        if (action != "locks" || !LockMask(value)) return false;
        const std::string_view id = profile ? profile : "";
        if (runtime == "xsystem35" && id.empty()) return Option(engine, "modifier_lock_mask", payload);
        if (!ProfileId(id)) return false;

        const auto state = ReadState(engine, state_);
        if (!state.is_object()) return false;
        const auto game = state.find("game");
        if (game == state.end() || !game->is_string() || game->get_ref<const std::string &>() != id) return false;
        if (runtime == "xsystem35") return Option(engine, "modifier_lock_mask", payload);
        const auto key = "modifier_lock_mask." + std::string(id);
        return Option(engine, key.c_str(), payload);
    } catch (...) {
        return false;
    }
}

void XSystemModifier::Reset(engine_handle_t engine) {
    if (engine && reporting_) Option(engine, "modifier_state", "0");
    requested_ = false;
    reporting_ = false;
    std::string{}.swap(state_);
}

} // namespace aether::native_host
