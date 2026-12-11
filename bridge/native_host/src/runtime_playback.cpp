#include "aether/native_host/runtime_playback.h"

#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM_MOD_RECOVERY)
#include "../../xsystem_tools/mod_manager.h"
#endif

#include "aether/native_host/game_render_settings.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/platform_requests.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/runtime_tick_pacer.h"
#include "aether/native_host/xsystem_modifier.h"
#include "engine_options.h"
#include "standalone_runtime_options.h"

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
#include "flutter_android_alerts.h"
#endif

#if defined(__ANDROID__) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
#include "runtime_playback_android.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_WEB_KIRIKIRI)
#include "web_kirikiri_project.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL) && (defined(__ANDROID__) || defined(AETHER_NATIVE_HOST_FLUTTER_IOS) || defined(__linux__))
#include <SDL_mixer.h>
#define AETHER_NATIVE_HOST_SOFTPAL_MIXER_PAUSE
#endif
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
#include "aether/native_host/runtime_playback_apple.h"
#include "aether/native_host/siglus_metal.h"
#include "game_frame_enhancement_settings.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
#include "aether/native_host/kirikiri_metal.h"
#endif
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && \
    defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
#include "aether/native_host/metal_provider_gpu.h"
#define AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
#include "aether/native_host/save_locations.h"
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_RFVP)
#define AETHER_NATIVE_HOST_RFVP_SAVE_STAGING
#endif
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
#include "aether/native_host/runtime_audio.h"
#include "aether/native_host/runtime_movies.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
#include "mobile_yuris_flash.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
#include "aether/native_host/minori_presentation.h"

#include <nlohmann/json.hpp>
#endif

#include <algorithm>
#include <chrono>
#include <exception>
#include <filesystem>
#include <limits>
#include <memory>
#include <new>
#include <optional>
#include <set>
#include <string_view>
#include <utility>

namespace aether::native_host {
LaunchRoute ResolvePlaybackLaunch(const LaunchEnvironment &environment, const LaunchRequest &request,
                                  std::string &error) {
    error.clear();
    auto route = ResolveLaunch(environment, request);
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM_MOD_RECOVERY)
    const auto is_alice_mod_runtime = [](std::string_view runtime) {
        return runtime == "xsystem4" || runtime == "xsystem35";
    };
    const bool detected = is_alice_mod_runtime(route.runtime) && route.host == LaunchHost::Native;
    // A MOD may have removed the only AIN or scenario ALD before an interruption.
    // A known card can recover that file and repeat detection before opening it.
    const bool previous = request.source == LaunchSource::Library && is_alice_mod_runtime(request.previous_runtime) &&
        std::find(environment.capabilities.native_sessions.begin(), environment.capabilities.native_sessions.end(),
                  request.previous_runtime) != environment.capabilities.native_sessions.end();
    if (detected || previous) {
        const auto &game_root = request.source == LaunchSource::Library ? request.path : route.root;
        const auto recovery = xsystem::recover_mods_for_launch(game_root);
        if (!recovery.error.empty())
            error = "Could not recover the interrupted game MOD transaction (" + recovery.error + ").";
        else if (recovery.recovered)
            route = ResolveLaunch(environment, request);
    }
#endif
    return route;
}
} // namespace aether::native_host

namespace routing = aether::native_host;
using Clock = std::chrono::steady_clock;

struct aether_runtime_playback {
    routing::RuntimeSession session;
    aether_runtime_playback_state state = AETHER_RUNTIME_IDLE;
    Clock::time_point last_tick;
    Clock::time_point startup_deadline;
    std::optional<routing::ArtemisRuntimeTicks> artemis_ticks;
    bool paused = false;
    bool kirikiri_full_plugins_on_open = false;
    std::string error;
    std::string launch_runtime;
    const char *launch_host = nullptr;
    const char *launch_reason = nullptr;
    aether_game_render_settings game_render{};
    uint32_t output_sampling = 0;
    const char *output_resolution = nullptr;
    aether_frame_output_size output_viewport{};
    std::string game_render_config_root;
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
    routing::GameFrameEnhancementSettings frame_enhancement;
#endif
    std::vector<uint8_t> pixels;
    routing::PlatformRequest platform_request;
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
    std::optional<aether::krkr2_runtime::FlutterAndroidAlerts> kirikiri_alerts;
#endif
    routing::RuntimeTextInput text_input;
    routing::XSystemModifier xsystem_modifier;
    std::set<int32_t> held_keys;
    std::set<std::pair<int32_t, int32_t>> held_buttons;
#if defined(AETHER_NATIVE_HOST_RFVP_SAVE_STAGING)
    std::filesystem::path rfvp_save_stage;

    void clear_rfvp_save_stage() {
        if (rfvp_save_stage.empty()) return;
        std::error_code error;
        std::filesystem::remove_all(rfvp_save_stage, error);
        rfvp_save_stage.clear();
    }
#endif
#if defined(AETHER_NATIVE_HOST_SOFTPAL_MIXER_PAUSE)
    std::vector<int> softpal_paused_channels;
    bool softpal_paused_music = false;

    void pause_softpal_audio(bool pause) {
        if (!pause) {
            for (const int channel : softpal_paused_channels) Mix_Resume(channel);
            softpal_paused_channels.clear();
            if (softpal_paused_music) Mix_ResumeMusic();
            softpal_paused_music = false;
            return;
        }
        if (!Mix_QuerySpec(nullptr, nullptr, nullptr)) return;
        const int channels = Mix_AllocateChannels(-1);
        for (int channel = 0; channel < channels; ++channel) {
            if (Mix_Playing(channel) && !Mix_Paused(channel)) {
                Mix_Pause(channel);
                softpal_paused_channels.push_back(channel);
            }
        }
        softpal_paused_music = Mix_PlayingMusic() && !Mix_PausedMusic();
        if (softpal_paused_music) Mix_PauseMusic();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
    bool kirikiri_metal = false;
#endif

#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    std::unique_ptr<routing::RuntimeAudio> audio;
    std::unique_ptr<routing::RuntimeMovies> movies;
    bool presented_movie = false;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
    std::unique_ptr<routing::MinoriPresentation> presentation;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
    std::unique_ptr<routing::MobileYurisFlash> yuris_flash;
    uint64_t yuris_flash_revision = 0;
    uint64_t yuris_source_serial = 0;
    uint64_t yuris_presented_serial = 0;
#endif

    bool set_engine_paused(bool pause) {
        const auto engine = session.handle();
        const auto result = pause ? engine_pause(engine) : engine_resume(engine);
#if defined(AETHER_NATIVE_HOST_SOFTPAL_MIXER_PAUSE)
        // The pinned SoftPal provider has no pause hooks. The host stops VM
        // ticks and pauses both the SDL mixer and any active native movies.
        if (result == ENGINE_RESULT_NOT_SUPPORTED && launch_runtime == "softpal") {
            pause_softpal_audio(pause);
            session.SetProviderMoviesPaused(pause);
            return true;
        }
#endif
        return result == ENGINE_RESULT_OK;
    }

    void close(aether_runtime_playback_state next_state = AETHER_RUNTIME_IDLE) {
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
        if (next_state == AETHER_RUNTIME_IDLE) kirikiri_alerts.reset();
        else if (kirikiri_alerts) kirikiri_alerts->StopCapture();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
        yuris_flash.reset();
        yuris_flash_revision = yuris_source_serial = yuris_presented_serial = 0;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
        presentation.reset();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
        movies.reset();
        audio.reset();
        presented_movie = false;
#endif
        text_input.Reset();
        xsystem_modifier.Reset(session.handle());
        if (state == AETHER_RUNTIME_PLAYING && paused) engine_resume(session.handle());
        session.Close();
#if defined(AETHER_NATIVE_HOST_RFVP_SAVE_STAGING)
        clear_rfvp_save_stage();
#endif
#if defined(AETHER_NATIVE_HOST_SOFTPAL_MIXER_PAUSE)
        softpal_paused_channels.clear();
        softpal_paused_music = false;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
        if (kirikiri_metal) {
            routing::EndKirikiriMetalPresentation();
            kirikiri_metal = false;
        }
#endif
        pixels = std::vector<uint8_t>();
        platform_request = {};
        held_keys.clear();
        held_buttons.clear();
        artemis_ticks.reset();
        game_render = {};
        output_sampling = 0;
        output_resolution = nullptr;
        output_viewport = {};
        game_render_config_root.clear();
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
        frame_enhancement = {};
#endif
        state = next_state;
        paused = false;
    }

    bool fail(std::string message) {
        close(AETHER_RUNTIME_FAILED);
        error = std::move(message);
        return false;
    }

    bool fail_engine() {
        const char *message = engine_get_last_error(session.handle());
        return fail(message && *message ? message : "The native game session could not continue.");
    }

    void finish_or_fail_engine() {
        const char *message = engine_get_last_error(session.handle());
        if (message && routing::RuntimeRequestedExit(message)) {
            close(AETHER_RUNTIME_FINISHED);
        } else {
            fail_engine();
        }
    }
};

#if defined(__ANDROID__) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
bool routing::AndroidPlaybackUsesArtemis(const aether_runtime_playback *player) {
    if (!player || player->state != AETHER_RUNTIME_OPENING || player->launch_runtime != "kirikiri") return false;
    return routing::RuntimeUsesArtemis(player->session.handle(), player->launch_runtime);
}
#endif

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
    if (!player) return;
    player->kirikiri_full_plugins_on_open = false;
    player->close();
}

extern "C" void aether_runtime_playback_set_kirikiri_plugin_load_mode(aether_runtime_playback *player,
                                                                    const char *mode) {
    if (player) {
        player->kirikiri_full_plugins_on_open = mode && std::string_view(mode) == ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL;
    }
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
    return aether_runtime_playback_open_library_game(player, path, selected_file, app_storage,
                                                      default_font, managed_library, nullptr);
}

static bool OpenLibraryGame(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library,
    const char *previous_runtime, const char *prior_game_root, const char *qlie_startup_script) {
    if (!player) return false;
    const auto plugin_mode = std::exchange(player->kirikiri_full_plugins_on_open, false)
        ? ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL : ENGINE_PLUGIN_LOAD_MODE_KRKRSDL3;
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
        if (previous_runtime) request.previous_runtime = previous_runtime;
        if (qlie_startup_script) request.qlie_startup_script = qlie_startup_script;
        const auto &sessions = routing::RegisterProviders();
        const routing::LaunchCapabilities capabilities{
            routing::RegisteredLaunchProviders(), sessions, {}, true};
        const routing::LaunchEnvironment environment{disk, capabilities, {}, {}, {}};
        std::string recovery_error;
        auto route = routing::ResolvePlaybackLaunch(environment, request, recovery_error);
        player->launch_runtime = route.runtime;
        player->launch_host = routing::LaunchHostName(route.host);
        player->launch_reason = routing::LaunchReasonName(route.reason);
        if (!recovery_error.empty()) return player->fail(recovery_error);
        if (route.host != routing::LaunchHost::Native) {
            return player->fail("Could not launch " + route.runtime + " (" +
                                routing::LaunchReasonName(route.reason) + ").");
        }

#if defined(AETHER_NATIVE_HOST_WITH_WEB_KIRIKIRI)
        if (route.runtime == "kirikiri") route.entry = routing::PrepareLegacyWebKirikiriEntry(route);
#endif
        const auto config_root = request.source == routing::LaunchSource::Library ? path : route.root.c_str();
        const auto game_render = aether_game_render_read_settings(config_root);
        const auto cache_path = routing::PrepareRuntimeGameCache(app_storage, path, managed_library);
        if (cache_path.empty()) return player->fail("The game cache is unavailable.");
        auto writable = routing::ResolvePlaybackWritablePath(route, app_storage, managed_library, prior_game_root);
#if defined(AETHER_NATIVE_HOST_RFVP_SAVE_STAGING)
        if (route.runtime == "rfvp") {
            namespace fs = std::filesystem;
            const auto game = fs::u8path(disk.DirectoryExists(path) ? path : route.root.c_str());
            player->rfvp_save_stage = routing::StageRfvpSavesForPlayback(route, game, fs::u8path(app_storage),
                fs::u8path(cache_path),
                managed_library ? fs::u8path(managed_library) : fs::path{},
                prior_game_root ? fs::u8path(prior_game_root) : fs::path{});
            if (!player->rfvp_save_stage.empty()) writable = player->rfvp_save_stage.u8string();
        }
#endif
        if (!writable) return player->fail("The game save directory is unavailable.");
        std::string wa2_flags;
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
        if (route.runtime == "wa2") {
            wa2_flags = routing::PrepareWa2SystemFlags(std::filesystem::u8path(route.root),
                std::filesystem::u8path(app_storage)).u8string();
            if (wa2_flags.empty()) return player->fail("Could not prepare the WA2 system flags directory.");
        }
#elif defined(AETHER_NATIVE_HOST_WITH_WEB_WA2)
        if (route.runtime == "wa2") {
            // Imported folders already live in the browser's writable game library.
            wa2_flags = (std::filesystem::u8path(route.root) / "savedata" / "wa2").u8string();
        }
#endif
        engine_create_desc_t description{};
        description.struct_size = sizeof(description);
        description.api_version = ENGINE_API_VERSION;
        description.writable_path_utf8 = writable->c_str();
        description.cache_path_utf8 = cache_path.c_str();
        if (player->session.Create(description, route.runtime) != ENGINE_RESULT_OK) return player->fail_engine();

        auto engine = player->session.handle();
        engine_option_t runtime{};
        runtime.key_utf8 = "runtime";
        runtime.value_utf8 = route.engine_option.c_str();
        engine_option_t font{};
        font.key_utf8 = route.runtime == "wa2" ? "wa2.font_path" : "default_font";
        font.value_utf8 = default_font;
#if defined(__linux__) && !defined(__ANDROID__) && defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI)
        if (route.runtime == "kirikiri") {
            const auto directory = (std::filesystem::u8path(default_font).parent_path() /
                                    "kirikiri-fonts").u8string();
            const engine_option_t fonts{"font_dir", directory.c_str()};
            if (disk.DirectoryExists(directory) && engine_set_option(engine, &fonts) != ENGINE_RESULT_OK) {
                return player->fail_engine();
            }
        }
#endif
        const engine_option_t flags{"wa2.system_flags_dir", wa2_flags.c_str()};
#if defined(AETHER_NATIVE_HOST_WITH_QLIE) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
        const engine_option_t qlie_saves{"qlie.save_directory", writable->c_str()};
#endif
        bool kirikiri = false;
        if (engine_set_option(engine, &runtime) != ENGINE_RESULT_OK ||
            engine_set_option(engine, &font) != ENGINE_RESULT_OK ||
            (!wa2_flags.empty() && engine_set_option(engine, &flags) != ENGINE_RESULT_OK) ||
#if defined(AETHER_NATIVE_HOST_WITH_QLIE) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
            (route.runtime == "qlie" && engine_set_option(engine, &qlie_saves) != ENGINE_RESULT_OK) ||
#endif
            routing::ConfigureStandaloneRuntime(engine, route, config_root, app_storage, plugin_mode,
                managed_library, prior_game_root, default_font, kirikiri) != ENGINE_RESULT_OK) {
            return player->fail_engine();
        }
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
        [[maybe_unused]] const bool artemis = player->session.PrepareArtemisMetal(route.engine_option, route.entry.c_str());
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
        if (route.runtime == "kirikiri" && !artemis) {
            player->kirikiri_metal = routing::BeginKirikiriMetalPresentation(engine);
        }
#endif
        auto open_game = engine_open_game_async;
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
        // KiriKiri caches its bootstrap thread for later engine work. The
        // Flutter Android host already calls this on its native owner thread.
        if (route.runtime == "kirikiri") {
            // Failed synchronous opens never reach the renderer check on the first tick.
            if (kirikiri) player->kirikiri_alerts.emplace();
            open_game = engine_open_game;
        }
#endif
        if (open_game(engine, route.entry.c_str(),
                route.startup_script.empty() ? nullptr : route.startup_script.c_str()) != ENGINE_RESULT_OK) {
            return player->fail_engine();
        }
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
        if (route.runtime == "yuris") {
            auto godot_user = std::filesystem::u8path(app_storage);
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
            godot_user = managed_library && *managed_library
                ? std::filesystem::u8path(managed_library).parent_path() : std::filesystem::path{};
#endif
            player->yuris_flash = std::make_unique<routing::MobileYurisFlash>(engine, std::filesystem::u8path(route.root),
                std::filesystem::u8path(cache_path), godot_user, default_font);
        }
#endif
        player->game_render = game_render;
        player->game_render_config_root = config_root;
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
        aether_runtime_playback_set_frame_enhancement(player, nullptr, nullptr);
#endif
        player->output_sampling = aether_game_render_sampling_flags(nullptr, game_render.scaling, nullptr);
        player->output_resolution = aether_game_render_resolve_output_resolution(nullptr, game_render.output_resolution,
                                                                                 nullptr);
        player->last_tick = Clock::now();
        player->startup_deadline = player->last_tick + std::chrono::seconds(30);
        player->state = AETHER_RUNTIME_OPENING;
        return true;
    } catch (const std::exception &error) {
        return player->fail(error.what());
    }
}

extern "C" bool aether_runtime_playback_open_library_game(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library,
    const char *previous_runtime) {
    return OpenLibraryGame(player, path, selected_file, app_storage, default_font,
                           managed_library, previous_runtime, nullptr, nullptr);
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
extern "C" bool aether_runtime_playback_open_ios_game(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library,
    const char *previous_runtime, const char *prior_game_root) {
    return OpenLibraryGame(player, path, selected_file, app_storage, default_font,
                           managed_library, previous_runtime, prior_game_root, nullptr);
}
#endif

extern "C" bool aether_runtime_playback_open_game_with_startup_script(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library,
    const char *previous_runtime, const char *prior_game_root, const char *qlie_startup_script) {
    return OpenLibraryGame(player, path, selected_file, app_storage, default_font,
                           managed_library, previous_runtime, prior_game_root, qlie_startup_script);
}

extern "C" aether_runtime_playback_state aether_runtime_playback_tick(aether_runtime_playback *player) {
    if (!player) return AETHER_RUNTIME_IDLE;
    const auto engine = player->session.handle();
    const auto now = Clock::now();
    if (player->state == AETHER_RUNTIME_OPENING) {
        uint32_t startup = ENGINE_STARTUP_STATE_IDLE;
        if (engine_get_startup_state(engine, &startup) != ENGINE_RESULT_OK) {
            player->fail_engine();
        } else if (startup == ENGINE_STARTUP_STATE_FAILED) {
            player->finish_or_fail_engine();
        } else if (startup == ENGINE_STARTUP_STATE_SUCCEEDED) {
            if (routing::RuntimeUsesArtemis(engine, player->launch_runtime)) {
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
                player->kirikiri_alerts.reset();
#endif
                player->artemis_ticks.emplace();
                player->last_tick = now;
            }
#if defined(AETHER_NATIVE_HOST_RFVP_SAVE_STAGING)
            player->clear_rfvp_save_stage();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
            const bool minori = player->launch_runtime == "minori";
            if (player->launch_runtime == "wa2" || minori || player->launch_runtime == "bgi" ||
                player->launch_runtime == "systemc" || player->launch_runtime == "kaguya" ||
                player->launch_runtime == "escude" || player->launch_runtime == "yuris" ||
                player->launch_runtime == "advhd" || player->launch_runtime == "nexas") {
                try {
                    player->audio = routing::RuntimeAudio::Create(engine, player->launch_runtime);
                    player->movies = routing::RuntimeMovies::Create(engine, player->launch_runtime);
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
                    if (minori) player->presentation = std::make_unique<routing::MinoriPresentation>();
#endif
                } catch (const std::exception &error) {
                    player->fail(error.what());
                    return player->state;
                }
            }
#endif
            player->state = AETHER_RUNTIME_PLAYING;
            if (player->paused && !player->set_engine_paused(true)) player->fail_engine();
        } else if (now > player->startup_deadline) {
            player->fail("Opening the game took too long.");
        }
    }
    if (player->state == AETHER_RUNTIME_PLAYING && !player->paused) {
        const auto elapsed = now - player->last_tick;
        player->last_tick = now;
        auto delta = static_cast<uint32_t>(std::min<int64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count(), 100));
        if (player->artemis_ticks) {
            const auto step = player->artemis_ticks->Advance(std::chrono::duration<double>(elapsed).count());
            if (!step) return player->state;
            delta = *step;
        }
        if (engine_tick(engine, delta) != ENGINE_RESULT_OK) {
            player->finish_or_fail_engine();
        } else {
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
            if (player->yuris_flash) player->yuris_flash->Tick(delta);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
            if (player->audio) player->audio->Tick(delta);
            if (player->movies) player->movies->Tick(delta);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
            if (player->presentation) player->presentation->Tick(delta);
#endif
        }
    }
    return player->state;
}

extern "C" bool aether_runtime_playback_uses_artemis(const aether_runtime_playback *player) {
    return player && player->artemis_ticks.has_value();
}

extern "C" bool aether_runtime_playback_set_paused(aether_runtime_playback *player, bool paused) {
    if (!player || (player->state != AETHER_RUNTIME_OPENING && player->state != AETHER_RUNTIME_PLAYING)) return false;
    if (player->paused == paused) return true;
    if (player->state == AETHER_RUNTIME_PLAYING) {
        if (!player->set_engine_paused(paused)) return player->fail_engine();
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
        if (player->yuris_flash) player->yuris_flash->SetGamePaused(paused);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
        if (player->audio) player->audio->SetPaused(paused);
        if (player->movies) player->movies->SetPaused(paused);
#endif
    }
    player->last_tick = Clock::now();
    if (player->artemis_ticks) player->artemis_ticks->Reset();
    player->paused = paused;
    if (paused) player->text_input.Reset();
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
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    if (player->movies && event->type == ENGINE_INPUT_EVENT_POINTER_DOWN &&
        player->movies->SkipOnPointerDown()) return;
#endif
    if (engine_send_input(engine, event) != ENGINE_RESULT_OK) return;
    // An isolated release can advance ONS even when its press was dropped.
    if (event->type == ENGINE_INPUT_EVENT_KEY_DOWN) player->held_keys.insert(event->key_code);
    if (event->type == ENGINE_INPUT_EVENT_POINTER_DOWN) player->held_buttons.insert(button);
}

extern "C" bool aether_runtime_playback_get_text_input(aether_runtime_playback *player,
                                                        aether_runtime_text_input_state *state) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING || player->paused) return false;
    const auto engine = player->session.handle();
    if (routing::VisualArtsHasTextInput(player->launch_runtime) || player->launch_runtime == "nexas")
        return player->text_input.ReadDirect(engine, state);
    return player->launch_runtime == "kirikiri" && player->text_input.Read(engine, state);
}

extern "C" bool aether_runtime_playback_edit_text(aether_runtime_playback *player,
                                                   const aether_runtime_text_edit *edit) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING || player->paused) return false;
    const auto engine = player->session.handle();
    if (routing::VisualArtsHasTextInput(player->launch_runtime) || player->launch_runtime == "nexas")
        return player->text_input.EditDirect(engine, edit);
    return player->launch_runtime == "kirikiri" && player->text_input.Edit(engine, edit);
}

extern "C" bool aether_runtime_playback_xsystem_modifier(aether_runtime_playback *player, const char *operation,
                                                        const char *payload, const char *profile,
                                                        const char **state_json) {
    if (state_json) *state_json = nullptr;
    if (!player || (player->state != AETHER_RUNTIME_OPENING && player->state != AETHER_RUNTIME_PLAYING)) return false;
    return player->xsystem_modifier.Perform(player->session.handle(), player->launch_runtime,
        player->state == AETHER_RUNTIME_PLAYING, operation, payload, profile, state_json);
}

#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
static nlohmann::json MinoriOverlayPayload(const routing::RuntimeOverlay &overlay) {
    auto labels = nlohmann::json::array();
    for (const auto &label : overlay.labels) {
        labels.push_back({{"text", label.text}, {"x", label.x}, {"y", label.y}, {"width", label.width},
                          {"height", label.height}, {"fontSize", label.font_size}, {"color", label.color},
                          {"visible", label.visible_characters}});
    }
    nlohmann::json payload{{"width", overlay.width}, {"height", overlay.height}, {"labels", std::move(labels)}};
    if (const auto &sprite = overlay.sprite) {
        payload["sprite"] = {{"path", sprite->path}, {"x", sprite->x}, {"y", sprite->y},
                             {"frames", sprite->frames}, {"frame", sprite->frame}};
    }
    return payload;
}

static bool PollMinoriRequest(aether_runtime_playback &player) {
    if (player.paused) return false;
    const auto engine = player.session.handle();
    auto &request = player.platform_request;
    for (int count = 0; count < 256 && routing::PollPlatformRequest(engine, request); ++count) {
        if (player.presentation->Handle(request) ||
            (player.audio && player.audio->Handle(request)) ||
            (player.movies && player.movies->Handle(request))) continue;
        if (request.operation == "minori_select") {
            const auto choices = routing::MinoriPresentation::Choices(request.argument);
            if (choices.empty()) {
                engine_submit_platform_response(engine, "minori_select", "index=-1");
                continue;
            }
            request.argument = nlohmann::json{{"options", choices}}.dump(
                -1, ' ', false, nlohmann::json::error_handler_t::replace);
        }
        return true;
    }
    const auto overlay = player.presentation->TakeOverlay();
    if (!overlay) return false;
    request = {"runtime_overlay", MinoriOverlayPayload(*overlay).dump(
        -1, ' ', false, nlohmann::json::error_handler_t::replace)};
    return true;
}
#endif

extern "C" bool aether_runtime_playback_poll_platform_request(aether_runtime_playback *player,
                                                               aether_runtime_platform_request *request) {
    if (!player || !request) return false;
    if (player->state == AETHER_RUNTIME_IDLE || player->state == AETHER_RUNTIME_OPENING) return false;
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_KIRIKIRI)
    if (player->kirikiri_alerts && player->kirikiri_alerts->Take(player->platform_request.argument)) {
        *request = {"kirikiri_alert", player->platform_request.argument.c_str()};
        return true;
    }
#endif
    if (player->state != AETHER_RUNTIME_PLAYING) return false;
#if defined(AETHER_NATIVE_HOST_WITH_MINORI_PLAYBACK)
    if (player->presentation) {
        if (!PollMinoriRequest(*player)) return false;
    } else
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    if (player->audio || player->movies) {
        if (player->paused) return false;
        const auto engine = player->session.handle();
        auto &pending = player->platform_request;
        for (int count = 0;; ++count) {
            if (count == 256 || !routing::PollPlatformRequest(engine, pending)) return false;
            if ((player->audio && player->audio->Handle(pending)) ||
                (player->movies && player->movies->Handle(pending))) continue;
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
            if (player->yuris_flash && player->yuris_flash->Handle(pending)) continue;
#elif defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS)
            if (player->launch_runtime == "yuris" && pending.operation == "yuris.flash.play") {
                engine_submit_platform_response(engine, "yuris.flash.ended",
                                                "result=error&message=flash_playback_unavailable");
                continue;
            }
#endif
            break;
        }
    } else
#endif
    if (!routing::PollPlatformRequest(player->session.handle(), player->platform_request)) return false;
    if (player->launch_runtime == "nexas" && player->platform_request.operation == "cursor_visible")
        player->platform_request.operation = "runtime_cursor_visible";
    *request = {player->platform_request.operation.c_str(), player->platform_request.argument.c_str()};
    return true;
}

extern "C" bool aether_runtime_playback_submit_platform_response(aether_runtime_playback *player,
                                                                  const char *operation, const char *argument) {
    return player && player->state == AETHER_RUNTIME_PLAYING && operation && argument &&
        engine_submit_platform_response(player->session.handle(), operation, argument) == ENGINE_RESULT_OK;
}

static bool NewPlaybackFrame(aether_runtime_playback *player, const uint64_t *previous_serial,
                             engine_frame_desc_t &next, const uint8_t *&movie_frame) {
    if (!player || player->state != AETHER_RUNTIME_PLAYING) return false;
    next.struct_size = sizeof(next);
    bool same_source = true;
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    if (player->movies) {
        movie_frame = player->movies->Frame(next);
        same_source = player->presented_movie == (movie_frame != nullptr);
    }
#endif
    if (!movie_frame) {
        const auto engine = player->session.handle();
        if ((player->launch_runtime == "xsystem4" || player->launch_runtime == "entisgls") &&
            player->pixels.empty()) {
            uint32_t rendered = 0;
            if (engine_get_frame_rendered_flag(engine, &rendered) == ENGINE_RESULT_OK && !rendered) return false;
        }
        if (engine_get_frame_desc(engine, &next) != ENGINE_RESULT_OK) return false;
    }
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
    if (player->yuris_flash) {
        const auto revision = movie_frame ? 0 : player->yuris_flash->Revision();
        if (previous_serial && *previous_serial == player->yuris_presented_serial && same_source &&
            player->yuris_source_serial == next.frame_serial && player->yuris_flash_revision == revision) return false;
        previous_serial = nullptr;
    }
#endif
    return next.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888 && next.width && next.height &&
        next.width <= next.stride_bytes / 4 &&
        next.height <= std::numeric_limits<size_t>::max() / next.stride_bytes &&
        (player->launch_runtime != "majiro" || next.frame_serial != 0) &&
        (!same_source || !previous_serial || *previous_serial != next.frame_serial);
}

extern "C" const uint8_t *aether_runtime_playback_read_frame(aether_runtime_playback *player,
                                                           const uint64_t *previous_serial,
                                                           engine_frame_desc_t *frame) {
    engine_frame_desc_t next{};
    const uint8_t *movie_frame = nullptr;
    if (!frame || !NewPlaybackFrame(player, previous_serial, next, movie_frame)) return nullptr;
    try {
        player->pixels.resize(static_cast<size_t>(next.stride_bytes) * next.height);
    } catch (const std::exception &error) {
        player->fail(error.what());
        return nullptr;
    }
    if (movie_frame) {
        std::copy_n(movie_frame, player->pixels.size(), player->pixels.data());
    } else {
        const auto engine = player->session.handle();
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
        if (player->kirikiri_metal) {
            const auto texture = routing::KirikiriMetalFrameTexture(engine, next);
            if (texture && routing::ReadKirikiriMetalFrame(texture, player->pixels.data(), player->pixels.size(), next.stride_bytes)) {
                *frame = next;
                return player->pixels.data();
            }
        }
#endif
        if (engine_read_frame_rgba(engine, player->pixels.data(), player->pixels.size()) != ENGINE_RESULT_OK) return nullptr;
    }
#if defined(AETHER_NATIVE_HOST_WITH_MOBILE_YURIS_FLASH)
    if (player->yuris_flash) {
        if (!movie_frame) player->yuris_flash->Composite(player->pixels.data(), next);
        player->yuris_flash_revision = movie_frame ? 0 : player->yuris_flash->Revision();
        player->yuris_source_serial = next.frame_serial;
        next.frame_serial = ++player->yuris_presented_serial;
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    player->presented_movie = movie_frame != nullptr;
#endif
    *frame = next;
    return player->pixels.data();
}

extern "C" const char *aether_runtime_playback_game_render_config_root(const aether_runtime_playback *player) {
    return player && !player->game_render_config_root.empty() ? player->game_render_config_root.c_str() : nullptr;
}

#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
extern "C" void aether_runtime_playback_set_frame_enhancement(
    aether_runtime_playback *player, const char *game_json, const char *app_json) {
    if (!player) return;
    try {
        player->frame_enhancement = routing::ResolveGameFrameEnhancementSettings(
            aether_runtime_playback_game_render_config_root(player), game_json, app_json);
    } catch (...) {
        player->frame_enhancement = {};
    }
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
    if (player->kirikiri_metal) routing::SetKirikiriMetalFrameEnhancement(player->frame_enhancement);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL)
    if (player->session.ArtemisMetalEnabled()) routing::SetArtemisMetalFrameEnhancement(player->frame_enhancement);
#endif
}

extern "C" bool aether_runtime_playback_frame_enhancement_requested(const aether_runtime_playback *player) {
    return player && player->frame_enhancement.Requested();
}

extern "C" bool aether_runtime_playback_metal_enhancement_active(const aether_runtime_playback *player) {
    if (!player) return false;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL)
    if (player->session.ArtemisMetalEnabled()) return routing::ArtemisMetalFrameEnhancementActive();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
    return player->kirikiri_metal && routing::KirikiriMetalFrameEnhancementActive();
#else
    return false;
#endif
}

extern "C" void aether_runtime_playback_configure_apple_frame_output(
    aether_runtime_playback *player, aether_frame_output_apple_renderer *renderer) {
    if (player && renderer) {
        routing::ConfigureAppleFrameEnhancement(renderer, player->frame_enhancement);
    }
}

extern "C" CVPixelBufferRef aether_runtime_playback_copy_metal_frame(
    aether_runtime_playback *player, const uint64_t *previous_serial, engine_frame_desc_t *frame) {
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL) || defined(AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL)
    engine_frame_desc_t next{};
    const uint8_t *movie_frame = nullptr;
    if (!player || !frame) return nullptr;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL)
    const bool artemis = player->session.ArtemisMetalEnabled() && player->artemis_ticks.has_value();
#else
    constexpr bool artemis = false;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
    const bool kirikiri = player->kirikiri_metal && !player->artemis_ticks.has_value();
#else
    constexpr bool kirikiri = false;
#endif
    if ((!artemis && !kirikiri) ||
        !NewPlaybackFrame(player, previous_serial, next, movie_frame) || movie_frame) return nullptr;
    const auto plan = aether_runtime_playback_output_plan(player, {next.width, next.height});
    CVPixelBufferRef buffer = nullptr;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_ARTEMIS_METAL)
    if (artemis) {
        const auto texture = routing::ArtemisMetalFrameTexture(player->session.handle(), next);
        if (texture) buffer = routing::CopyArtemisMetalFrame(texture, plan);
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
    if (kirikiri) {
        const auto texture = routing::KirikiriMetalFrameTexture(player->session.handle(), next);
        if (texture) buffer = routing::CopyKirikiriMetalFrame(texture, plan);
    }
#endif
    if (buffer) {
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
        player->presented_movie = false;
#endif
        *frame = next;
        return buffer;
    }
#endif
    return nullptr;
}

extern "C" CVPixelBufferRef aether_runtime_playback_copy_siglus_metal_frame(
    aether_runtime_playback *player, const uint64_t *previous_serial, engine_frame_desc_t *frame,
    aether_frame_output_apple_renderer *renderer, aether_siglus_metal_frame_status *status) {
    if (!status) return nullptr;
    *status = AETHER_SIGLUS_METAL_UNAVAILABLE;
    if (!player || player->launch_runtime != "siglus" || !frame || !renderer) return nullptr;
    engine_frame_desc_t next{};
    const uint8_t *movie_frame = nullptr;
    if (!NewPlaybackFrame(player, nullptr, next, movie_frame) || movie_frame) return nullptr;
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    if (player->presented_movie) previous_serial = nullptr;
#endif
    uint64_t texture = 0;
    *status = routing::GetSiglusMetalFrame(player->session.handle(), previous_serial, &next, &texture);
    if (*status != AETHER_SIGLUS_METAL_READY) return nullptr;
    const auto plan = aether_runtime_playback_output_plan(player, {next.width, next.height});
    auto buffer = routing::CopySiglusMetalFrame(texture, renderer, plan, *status);
    if (!buffer) return nullptr;
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA)
    player->presented_movie = false;
#endif
    *frame = next;
    return buffer;
}

#endif

extern "C" bool aether_runtime_playback_launch_info(const aether_runtime_playback *player,
                                                     aether_runtime_launch_info *info) {
    if (!player || !info || !player->launch_host) return false;
    *info = {player->launch_runtime.c_str(), player->launch_host, player->launch_reason};
    return true;
}

extern "C" const char *aether_runtime_playback_game_scaling(const aether_runtime_playback *player) {
    return player ? player->game_render.scaling : nullptr;
}

extern "C" void aether_runtime_playback_set_output_sampling(aether_runtime_playback *player,
                                                           const char *override_mode, const char *default_mode) {
    if (player) {
        player->output_sampling = aether_game_render_sampling_flags(override_mode, player->game_render.scaling,
                                                                   default_mode);
    }
}

extern "C" uint32_t aether_runtime_playback_output_sampling(const aether_runtime_playback *player) {
    return player ? player->output_sampling : 0;
}

extern "C" void aether_runtime_playback_set_output_resolution(aether_runtime_playback *player,
                                                              const char *override_mode, const char *default_mode) {
    if (player) {
        player->output_resolution = aether_game_render_resolve_output_resolution(
            override_mode, player->game_render.output_resolution, default_mode);
    }
}

extern "C" void aether_runtime_playback_set_output_viewport(aether_runtime_playback *player,
                                                            aether_frame_output_size viewport) {
    if (player) player->output_viewport = viewport;
}

extern "C" aether_frame_output_plan aether_runtime_playback_output_plan(const aether_runtime_playback *player,
                                                                       aether_frame_output_size source) {
    return aether_frame_output_make_plan(source, player ? player->output_resolution : nullptr,
        player ? player->output_viewport : aether_frame_output_size{}, player ? player->output_sampling : 0);
}

extern "C" aether_frame_output_size aether_runtime_playback_output_size(const aether_runtime_playback *player,
                                                                      aether_frame_output_size source) {
    return aether_runtime_playback_output_plan(player, source).output;
}

extern "C" const char *aether_runtime_playback_error(const aether_runtime_playback *player) {
    return player && !player->error.empty() ? player->error.c_str() : nullptr;
}
