#include "aether/native_host/runtime_playback.h"

#include "aether/native_host/launch_router.h"
#include "aether/native_host/platform_requests.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_session.h"

#include <algorithm>
#include <chrono>
#include <exception>
#include <limits>
#include <new>
#include <set>
#include <utility>

namespace routing = aether::native_host;
using Clock = std::chrono::steady_clock;

struct aether_runtime_playback {
    routing::RuntimeSession session;
    aether_runtime_playback_state state = AETHER_RUNTIME_IDLE;
    Clock::time_point last_tick;
    Clock::time_point startup_deadline;
    bool paused = false;
    std::string error;
    std::string launch_runtime;
    const char *launch_host = nullptr;
    const char *launch_reason = nullptr;
    std::vector<uint8_t> pixels;
    routing::PlatformRequest platform_request;
    std::set<int32_t> held_keys;
    std::set<std::pair<int32_t, int32_t>> held_buttons;

    void close() {
        if (state == AETHER_RUNTIME_PLAYING && paused) engine_resume(session.handle());
        session.Close();
        pixels = std::vector<uint8_t>();
        platform_request = {};
        held_keys.clear();
        held_buttons.clear();
        state = AETHER_RUNTIME_IDLE;
        paused = false;
    }

    bool fail(std::string message) {
        close();
        error = std::move(message);
        state = AETHER_RUNTIME_FAILED;
        return false;
    }

    bool fail_engine() {
        const char *message = engine_get_last_error(session.handle());
        return fail(message && *message ? message : "The native game session could not continue.");
    }
};

extern "C" size_t aether_runtime_playback_provider_count(void) {
    return routing::RegisterProviders().size();
}

extern "C" const char *aether_runtime_playback_provider_at(size_t index) {
    const auto &providers = routing::RegisterProviders();
    return index < providers.size() ? providers[index].c_str() : nullptr;
}

extern "C" aether_runtime_playback *aether_runtime_playback_create(void) {
    return new (std::nothrow) aether_runtime_playback;
}

extern "C" void aether_runtime_playback_destroy(aether_runtime_playback *player) {
    aether_runtime_playback_close(player);
    delete player;
}

extern "C" void aether_runtime_playback_close(aether_runtime_playback *player) {
    if (player) player->close();
}

extern "C" bool aether_runtime_playback_open(aether_runtime_playback *player, const char *path,
                                             const char *selected_file, const char *app_storage,
                                             const char *default_font) {
    return aether_runtime_playback_open_with_library(player, path, selected_file, app_storage,
                                                      default_font, nullptr);
}

extern "C" bool aether_runtime_playback_open_with_library(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library) {
    if (!player) return false;
    player->close();
    player->error.clear();
    player->launch_host = nullptr;
    try {
        const auto &disk = aether::game_detection::DiskFiles();
        if (!path || (!disk.DirectoryExists(path) && !disk.FileExists(path))) {
            return player->fail("The game location is unavailable. Import it again to renew access.");
        }
        if (!default_font || !*default_font) return player->fail("The bundled runtime font is missing.");
        if (!app_storage || !*app_storage) return player->fail("Application storage is unavailable.");

        routing::LaunchRequest request;
        request.path = path;
        request.source = disk.FileExists(path) ? routing::LaunchSource::Direct : routing::LaunchSource::Library;
        request.host = routing::HostPreference::Native;
        if (selected_file) request.selected_file = selected_file;
        const auto &sessions = routing::RegisterProviders();
        const routing::LaunchCapabilities capabilities{
            routing::RegisteredLaunchProviders(), sessions, {}, true};
        const routing::LaunchEnvironment environment{disk, capabilities, {}, {}, {}};
        const auto route = routing::ResolveLaunch(environment, request);
        player->launch_runtime = route.runtime;
        player->launch_host = routing::LaunchHostName(route.host);
        player->launch_reason = routing::LaunchReasonName(route.reason);
        if (route.host != routing::LaunchHost::Native) {
            return player->fail("Could not launch " + route.runtime + " (" +
                                routing::LaunchReasonName(route.reason) + ").");
        }

        const auto cache_path = routing::PrepareRuntimeGameCache(app_storage, path, managed_library);
        if (cache_path.empty()) return player->fail("The game cache is unavailable.");
        const auto writable = routing::RuntimeWritablePath(route, app_storage);
        if (writable.empty()) return player->fail("The game save directory is unavailable.");
        engine_create_desc_t description{};
        description.struct_size = sizeof(description);
        description.api_version = ENGINE_API_VERSION;
        description.writable_path_utf8 = writable.c_str();
        description.cache_path_utf8 = cache_path.c_str();
        if (player->session.Create(description) != ENGINE_RESULT_OK) return player->fail_engine();

        auto engine = player->session.handle();
        engine_option_t runtime{};
        runtime.key_utf8 = "runtime";
        runtime.value_utf8 = route.engine_option.c_str();
        engine_option_t font{};
        font.key_utf8 = "default_font";
        font.value_utf8 = default_font;
        if (engine_set_option(engine, &runtime) != ENGINE_RESULT_OK ||
            engine_set_option(engine, &font) != ENGINE_RESULT_OK ||
            routing::ConfigureStandaloneRuntime(engine, route.runtime,
                disk.DirectoryExists(path) ? path : route.root.c_str()) != ENGINE_RESULT_OK ||
            engine_open_game_async(engine, route.entry.c_str(),
                route.startup_script.empty() ? nullptr : route.startup_script.c_str()) != ENGINE_RESULT_OK) {
            return player->fail_engine();
        }
        player->last_tick = Clock::now();
        player->startup_deadline = player->last_tick + std::chrono::seconds(30);
        player->state = AETHER_RUNTIME_OPENING;
        return true;
    } catch (const std::exception &error) {
        return player->fail(error.what());
    }
}

extern "C" aether_runtime_playback_state aether_runtime_playback_tick(aether_runtime_playback *player) {
    if (!player) return AETHER_RUNTIME_IDLE;
    const auto engine = player->session.handle();
    const auto now = Clock::now();
    if (player->state == AETHER_RUNTIME_OPENING) {
        uint32_t startup = ENGINE_STARTUP_STATE_IDLE;
        if (engine_get_startup_state(engine, &startup) != ENGINE_RESULT_OK || startup == ENGINE_STARTUP_STATE_FAILED) {
            player->fail_engine();
        } else if (startup == ENGINE_STARTUP_STATE_SUCCEEDED) {
            player->state = AETHER_RUNTIME_PLAYING;
            if (player->paused && engine_pause(engine) != ENGINE_RESULT_OK) player->fail_engine();
        } else if (now > player->startup_deadline) {
            player->fail("Opening the game took too long.");
        }
    }
    if (player->state == AETHER_RUNTIME_PLAYING && !player->paused) {
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - player->last_tick).count();
        player->last_tick = now;
        if (engine_tick(engine, static_cast<uint32_t>(std::min<int64_t>(elapsed, 100))) != ENGINE_RESULT_OK) {
            const char *message = engine_get_last_error(engine);
            if (message && routing::RuntimeRequestedExit(message)) {
                player->close();
                player->state = AETHER_RUNTIME_FINISHED;
            } else {
                player->fail_engine();
            }
        }
    }
    return player->state;
}

extern "C" bool aether_runtime_playback_set_paused(aether_runtime_playback *player, bool paused) {
    if (!player || (player->state != AETHER_RUNTIME_OPENING && player->state != AETHER_RUNTIME_PLAYING)) return false;
    if (player->paused == paused) return true;
    if (player->state == AETHER_RUNTIME_PLAYING) {
        const auto engine = player->session.handle();
        if ((paused ? engine_pause(engine) : engine_resume(engine)) != ENGINE_RESULT_OK) return player->fail_engine();
    }
    player->last_tick = Clock::now();
    player->paused = paused;
    return true;
}

extern "C" void aether_runtime_playback_input(aether_runtime_playback *player, const engine_input_event_t *event) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING || !event ||
        event->struct_size < sizeof(*event)) return;
    const auto engine = player->session.handle();
    const auto button = std::make_pair(event->pointer_id, event->button);
    if (event->type == ENGINE_INPUT_EVENT_KEY_UP) {
        if (!player->held_keys.erase(event->key_code)) return;
    } else if (event->type == ENGINE_INPUT_EVENT_POINTER_UP) {
        if (!player->held_buttons.erase(button)) return;
    } else if (player->paused) {
        return;
    }
    if (engine_send_input(engine, event) != ENGINE_RESULT_OK) return;
    // An isolated release can advance ONS even when its press was dropped.
    if (event->type == ENGINE_INPUT_EVENT_KEY_DOWN) player->held_keys.insert(event->key_code);
    if (event->type == ENGINE_INPUT_EVENT_POINTER_DOWN) player->held_buttons.insert(button);
}

extern "C" bool aether_runtime_playback_poll_platform_request(aether_runtime_playback *player,
                                                               aether_runtime_platform_request *request) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING || !request ||
        !routing::PollPlatformRequest(player->session.handle(), player->platform_request)) return false;
    *request = {player->platform_request.operation.c_str(), player->platform_request.argument.c_str()};
    return true;
}

extern "C" bool aether_runtime_playback_submit_platform_response(aether_runtime_playback *player,
                                                                  const char *operation, const char *argument) {
    return player && player->state == AETHER_RUNTIME_PLAYING && operation && argument &&
        engine_submit_platform_response(player->session.handle(), operation, argument) == ENGINE_RESULT_OK;
}

extern "C" const uint8_t *aether_runtime_playback_read_frame(aether_runtime_playback *player,
                                                           const uint64_t *previous_serial,
                                                           engine_frame_desc_t *frame) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING || !frame) return nullptr;
    engine_frame_desc_t next{};
    next.struct_size = sizeof(next);
    const auto engine = player->session.handle();
    if ((player->launch_runtime == "xsystem4" || player->launch_runtime == "entisgls") &&
        player->pixels.empty()) {
        uint32_t rendered = 0;
        if (engine_get_frame_rendered_flag(engine, &rendered) == ENGINE_RESULT_OK && !rendered) return nullptr;
    }
    if (engine_get_frame_desc(engine, &next) != ENGINE_RESULT_OK ||
        next.pixel_format != ENGINE_PIXEL_FORMAT_RGBA8888 || !next.width || !next.height ||
        next.width > next.stride_bytes / 4 ||
        next.height > std::numeric_limits<size_t>::max() / next.stride_bytes ||
        (player->launch_runtime == "majiro" && next.frame_serial == 0) ||
        (previous_serial && *previous_serial == next.frame_serial)) return nullptr;
    try {
        player->pixels.resize(static_cast<size_t>(next.stride_bytes) * next.height);
    } catch (const std::exception &error) {
        player->fail(error.what());
        return nullptr;
    }
    if (engine_read_frame_rgba(engine, player->pixels.data(), player->pixels.size()) != ENGINE_RESULT_OK) return nullptr;
    *frame = next;
    return player->pixels.data();
}

extern "C" bool aether_runtime_playback_launch_info(const aether_runtime_playback *player,
                                                     aether_runtime_launch_info *info) {
    if (!player || !info || !player->launch_host) return false;
    *info = {player->launch_runtime.c_str(), player->launch_host, player->launch_reason};
    return true;
}

extern "C" const char *aether_runtime_playback_error(const aether_runtime_playback *player) {
    return player && !player->error.empty() ? player->error.c_str() : nullptr;
}
