#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_playback.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/save_locations.h"
#include "aether/native_host/video_catalog.h"
#include "surface_frame.h"
#include "tyrano_asar.h"

#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
#include "aether/native_host/save_exchange.h"
#endif
#if defined(AETHER_FLUTTER_ANDROID_ARTEMIS)
#include "runtime_playback_android.h"
#endif
#if defined(AETHER_FLUTTER_ANDROID_MAJIRO)
#include "android_majiro.h"
#endif
#if defined(AETHER_FLUTTER_ANDROID_CMVS)
#include "android_cmvs.h"
#endif
#if defined(AETHER_FLUTTER_ANDROID_MAGES)
#include "android_mages.h"
#endif
#if defined(AETHER_FLUTTER_ANDROID_SIGLUS)
#include "android_siglus.h"
#endif

#include <jni.h>
#include <nlohmann/json.hpp>

#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <optional>
#include <string>
#include <vector>

// Reuse the existing Android application context holder in engine_api.
extern "C" void Java_org_github_krkr2_aetherkiri_EngineBridge_nativeSetApplicationContext(
    JNIEnv *, jobject, jobject);

namespace {
namespace routing = aether::native_host;
namespace fs = std::filesystem;
using Json = nlohmann::json;

struct Playback {
    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
        player{aether_runtime_playback_create(), aether_runtime_playback_destroy};
    std::optional<uint64_t> serial;
    engine_frame_desc_t frame{};
    std::vector<uint8_t> pixels;
    bool pending_frame = false;
    bool refresh_frame = false;
};

Playback &FromHandle(jlong handle) {
    return *reinterpret_cast<Playback *>(handle);
}

std::string ReadUtf8(JNIEnv *env, jbyteArray bytes) {
    if (!bytes) return {};
    const auto length = env->GetArrayLength(bytes);
    std::string text(length, '\0');
    env->GetByteArrayRegion(bytes, 0, length, reinterpret_cast<jbyte *>(text.data()));
    return text;
}

// Escape Unicode so the JSON can pass through JNI's modified UTF-8 API.
jstring WriteJson(JNIEnv *env, const Json &data) {
    return env->NewStringUTF(data.dump(-1, ' ', true, Json::error_handler_t::replace).c_str());
}

Json Error(const aether_runtime_playback *player) {
    const char *message = aether_runtime_playback_error(player);
    return message ? Json(message) : Json(nullptr);
}

bool EnsureDirectory(const fs::path &path) {
    std::error_code error;
    const auto status = fs::symlink_status(path, error);
    if (status.type() == fs::file_type::not_found) {
        return fs::create_directory(path, error) && !error;
    }
    return !error && fs::is_directory(status);
}

fs::path TyranoStorage(const fs::path &game) {
    // Android's folder importer owns this private copy, including any
    // savedata supplied through SAF. No legacy Godot app grant is required.
    const auto savedata = game / "savedata";
    const auto bank = savedata / "tyranoscript";
    if (!EnsureDirectory(savedata) || !EnsureDirectory(bank)) return {};
    for (const auto *name : {"local_storage.json", "local_storage.json.bak", "local_storage.json.new"}) {
        const auto status = fs::symlink_status(bank / name);
        if (status.type() != fs::file_type::not_found && !fs::is_regular_file(status)) return {};
    }
    return bank / "local_storage.json";
}

aether_tyrano_launch_job *TyranoJob(jlong handle) {
    return reinterpret_cast<aether_tyrano_launch_job *>(handle);
}
} // namespace

#define RUNTIME_JNI(name) Java_org_github_krkr2_aether_flutter_preview_NativeRuntime_##name

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(initialize)(JNIEnv *env, jobject self, jobject context) {
    Java_org_github_krkr2_aetherkiri_EngineBridge_nativeSetApplicationContext(env, self, context);
#if defined(AETHER_FLUTTER_ANDROID_SIGLUS)
    routing::InitializeAndroidSiglus(env, context);
#endif
#if defined(AETHER_FLUTTER_ANDROID_MAJIRO)
    routing::InitializeAndroidMajiro(env, context);
#endif
#if defined(AETHER_FLUTTER_ANDROID_CMVS)
    routing::InitializeAndroidCmvs(env, context);
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(providers)(JNIEnv *env, jobject) {
    Json providers = Json::array();
    for (size_t index = 0; index < aether_runtime_playback_provider_count(); ++index) {
        providers.push_back(aether_runtime_playback_provider_at(index));
    }
    return WriteJson(env, providers);
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(saveArchivesLinked)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    return true;
#else
    return false;
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(saveExchange)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray storage, jbyteArray library, jbyteArray title,
    jbyteArray runtime, jbyteArray launch, jbyteArray archive, jbyteArray backup) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    const auto previous = ReadUtf8(env, backup);
    std::unique_ptr<char, decltype(&aether_save_exchange_free)> report(aether_save_exchange_with_library(
        ReadUtf8(env, game).c_str(), ReadUtf8(env, storage).c_str(), ReadUtf8(env, title).c_str(),
        ReadUtf8(env, runtime).c_str(), ReadUtf8(env, launch).c_str(), ReadUtf8(env, archive).c_str(),
        backup ? previous.c_str() : nullptr, ReadUtf8(env, library).c_str()), aether_save_exchange_free);
    if (report) {
        const auto result = Json::parse(report.get(), nullptr, false);
        if (result.is_object()) return WriteJson(env, result);
    }
    return WriteJson(env, {{"error", "save_file_access"}});
#else
    return WriteJson(env, {{"error", "save_location_unavailable"}});
#endif
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(magesDataLinked)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_MAGES)
    return true;
#else
    return false;
#endif
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(registerMagesWithData)(
    JNIEnv *env, jobject, jbyteArray path) {
#if defined(AETHER_FLUTTER_ANDROID_MAGES)
    return routing::RegisterAndroidMages(ReadUtf8(env, path));
#else
    (void)env;
    (void)path;
    return false;
#endif
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(flashPlaybackLinked)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_FLASH)
    return true;
#else
    return false;
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(flashCatalog)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray relative, jint query) {
    try {
        const auto root = ReadUtf8(env, path);
        const auto entry = ReadUtf8(env, relative);
        std::unique_ptr<char, decltype(&aether_video_catalog_free)> result(
            aether_flash_catalog(root.c_str(), entry.c_str(), static_cast<aether_video_query>(query)),
            aether_video_catalog_free);
        return result ? WriteJson(env, Json::parse(result.get())) : nullptr;
    } catch (const std::exception &) {
        return nullptr;
    }
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(inspect)(
    JNIEnv *env, jobject, jbyteArray path, jboolean tyrano_available, jboolean renpy_available,
    jbyteArray previous_runtime) {
    try {
        const auto &sessions = routing::RegisterProviders();
        routing::LaunchCapabilities capabilities{routing::RegisteredLaunchProviders(), sessions, {}, true};
        if (tyrano_available) capabilities.dedicated_players.emplace_back("tyranoscript");
        if (renpy_available) capabilities.dedicated_players.emplace_back("renpy");
        const routing::LaunchEnvironment environment{
            aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto info = routing::InspectGameImport(environment, ReadUtf8(env, path),
                                                    ReadUtf8(env, previous_runtime));
        if (!info) return nullptr;
        Json result{
            {"title", info->title.empty() ? "Game" : info->title},
            {"runtime", info->metadata.engine},
            {"metadataSignals", info->metadata.signals},
            {"canPlay", info->route.host == routing::LaunchHost::Native ||
                        info->route.host == routing::LaunchHost::Dedicated},
            {"routeReason", routing::LaunchReasonName(info->route.reason)},
        };
        if (!info->launch_file.empty()) result["launchFile"] = info->launch_file;
        return WriteJson(env, result);
    } catch (const std::exception &) {
        return nullptr;
    }
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(prepareRenpy)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray storage, jbyteArray library) {
    const auto failure = [&](const char *reason) { return WriteJson(env, {{"error", reason}}); };
    try {
        const routing::LaunchCapabilities capabilities{{}, {}, {"renpy"}, false};
        const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto source = ReadUtf8(env, path);
        const auto writable = ReadUtf8(env, storage);
        const auto managed = ReadUtf8(env, library);
        const auto route = routing::ResolveLaunch(environment, {routing::LaunchSource::Library, source});
        if (route.player != "renpy") return failure("invalid_project");
        if (route.host != routing::LaunchHost::Dedicated) return failure(routing::LaunchReasonName(route.reason));
        const auto root = fs::canonical(fs::u8path(route.root));
        const auto imported = root.lexically_relative(fs::canonical(fs::u8path(managed)));
        const auto game = fs::canonical(root / fs::u8path(route.entry));
        const auto entry = game.lexically_relative(root);
        if (imported.empty() || imported == "." || *imported.begin() == ".." ||
            entry.empty() || *entry.begin() == ".." || !fs::is_directory(game))
            return failure("invalid_project");

        const auto saves = routing::ResolveSaveLocations({root, fs::u8path(writable), "renpy"});
        if (!saves.restore_error.empty() || !saves.for_restore.count("main"))
            return failure("storage_unavailable");
        const auto cache = routing::PrepareRuntimeGameCache(writable.c_str(), source.c_str(), managed.c_str());
        if (cache.empty()) return failure("session_unavailable");
        const auto parent = fs::u8path(cache) / "renpy";
        const auto session = parent / "session";
        if (!EnsureDirectory(parent) || !EnsureDirectory(session)) return failure("session_unavailable");
        return WriteJson(env, {{"root", root.u8string()}, {"game", game.u8string()},
            {"saves", saves.for_restore.at("main").root.u8string()}, {"session", session.u8string()}});
    } catch (const std::exception &) {
        return failure("session_unavailable");
    }
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(createTyranoJob)(JNIEnv *, jobject) {
    return reinterpret_cast<jlong>(new (std::nothrow) aether_tyrano_launch_job);
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(cancelTyranoJob)(JNIEnv *, jobject, jlong handle) {
    if (auto *job = TyranoJob(handle)) job->cancelled.store(true);
}

extern "C" JNIEXPORT jint JNICALL RUNTIME_JNI(tyranoJobProgress)(JNIEnv *, jobject, jlong handle) {
    const auto *job = TyranoJob(handle);
    return job ? job->progress.load() : -1;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(destroyTyranoJob)(JNIEnv *, jobject, jlong handle) {
    delete TyranoJob(handle);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(prepareTyrano)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray storage, jbyteArray library) {
    const auto failure = [&](const char *reason) { return WriteJson(env, {{"error", reason}}); };
    auto *job = TyranoJob(handle);
    if (!job) return failure("session_unavailable");
    try {
        if (job->cancelled.load()) return failure("cancelled");
        const routing::LaunchCapabilities capabilities{{}, {}, {"tyranoscript"}, false};
        const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto source = ReadUtf8(env, path);
        const auto route = routing::ResolveLaunch(environment, {routing::LaunchSource::Library, source});
        if (route.player != "tyranoscript") return failure("invalid_project");
        if (route.host != routing::LaunchHost::Dedicated) return failure(routing::LaunchReasonName(route.reason));
        const auto root = fs::canonical(fs::u8path(route.root));
        const auto relative = fs::u8path(route.entry);
        auto entry = fs::canonical(root / relative);
        const auto resolved = entry.lexically_relative(root);
        if (resolved.empty() || *resolved.begin() == ".." || !fs::is_regular_file(entry))
            return failure("invalid_project");

        if (relative.extension() == ".asar") {
            const auto cache = routing::PrepareRuntimeGameCache(
                ReadUtf8(env, storage).c_str(), source.c_str(), ReadUtf8(env, library).c_str());
            if (cache.empty()) return failure("asar_preparation_failed");
            entry = routing::PrepareTyranoAsar(root, relative, fs::u8path(cache), *job);
            if (job->cancelled.load()) return failure("cancelled");
            if (entry.empty()) return failure("asar_preparation_failed");
        }
        if (job->cancelled.load()) return failure("cancelled");
        const auto save = TyranoStorage(root);
        if (save.empty()) return failure("storage_unavailable");
        return WriteJson(env, {{"entry", entry.u8string()}, {"storage", save.u8string()}});
    } catch (const std::exception &) {
        return failure("invalid_project");
    }
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(manageCache)(
    JNIEnv *env, jobject, jbyteArray storage, jbyteArray path, jbyteArray library, jboolean clear) {
    const auto directory = ReadUtf8(env, storage);
    int64_t bytes = 0;
    bool success;
    if (path) {
        const auto game = ReadUtf8(env, path);
        const auto managed = ReadUtf8(env, library);
        success = clear
            ? aether_runtime_cache_clear_game(directory.c_str(), game.c_str(), managed.c_str())
            : aether_runtime_cache_measure_game(directory.c_str(), game.c_str(), managed.c_str(), &bytes);
    } else {
        success = clear
            ? aether_runtime_cache_clear(directory.c_str())
            : aether_runtime_cache_measure(directory.c_str(), &bytes);
    }
    return success ? bytes : -1;
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(create)(JNIEnv *, jobject) {
    auto playback = std::unique_ptr<Playback>(new (std::nothrow) Playback);
    return playback && playback->player ? reinterpret_cast<jlong>(playback.release()) : 0;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(destroy)(JNIEnv *, jobject, jlong handle) {
    delete &FromHandle(handle);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(open)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime) {
    auto *player = FromHandle(handle).player.get();
    const bool started = aether_runtime_playback_open_library_game(
        player, ReadUtf8(env, path).c_str(), ReadUtf8(env, selected).c_str(),
        ReadUtf8(env, app_storage).c_str(), ReadUtf8(env, font).c_str(), ReadUtf8(env, library).c_str(),
        ReadUtf8(env, previous_runtime).c_str());
    Json reply{{"started", started}};
    aether_runtime_launch_info route{};
    if (aether_runtime_playback_launch_info(player, &route)) {
        reply["route"] = {{"runtime", route.runtime}, {"host", route.host}, {"reason", route.reason}};
    }
#if defined(AETHER_FLUTTER_ANDROID_ARTEMIS)
    if (started && routing::AndroidPlaybackUsesArtemis(player)) reply["usesArtemis"] = true;
#endif
    if (!started) reply["message"] = Error(player);
    return WriteJson(env, reply);
}

extern "C" JNIEXPORT jint JNICALL RUNTIME_JNI(tick)(JNIEnv *, jobject, jlong handle) {
    return aether_runtime_playback_tick(FromHandle(handle).player.get());
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(error)(JNIEnv *env, jobject, jlong handle) {
    return WriteJson(env, {{"message", Error(FromHandle(handle).player.get())}});
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(setPaused)(
    JNIEnv *, jobject, jlong handle, jboolean paused) {
    return aether_runtime_playback_set_paused(FromHandle(handle).player.get(), paused);
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(input)(
    JNIEnv *, jobject, jlong handle, jint type, jint key, jint unicode, jdouble x,
    jdouble y, jdouble scroll, jint button, jint pointer, jint modifiers, jboolean cancelled) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = type;
    event.key_code = key;
    event.unicode_codepoint = unicode;
    event.x = x;
    event.y = y;
    event.delta_y = scroll;
    event.button = button;
    event.pointer_id = pointer;
    event.modifiers = modifiers;
    if (cancelled) event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    aether_runtime_playback_input(FromHandle(handle).player.get(), &event);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(pollRequest)(JNIEnv *env, jobject, jlong handle) {
    aether_runtime_platform_request request{};
    if (!aether_runtime_playback_poll_platform_request(FromHandle(handle).player.get(), &request)) return nullptr;
    return WriteJson(env, {{"operation", request.operation}, {"argument", request.argument}});
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(submitResponse)(
    JNIEnv *env, jobject, jlong handle, jbyteArray operation, jbyteArray argument) {
    return aether_runtime_playback_submit_platform_response(FromHandle(handle).player.get(),
        ReadUtf8(env, operation).c_str(), ReadUtf8(env, argument).c_str());
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(siglusKey)(
    JNIEnv *, jobject, jlong handle, jint key, jboolean pressed) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = pressed ? ENGINE_INPUT_EVENT_KEY_DOWN : ENGINE_INPUT_EVENT_KEY_UP;
    event.key_code = key;
    aether_runtime_playback_input(FromHandle(handle).player.get(), &event);
}

static jbyteArray CopyRgbaFrame(JNIEnv *env, const engine_frame_desc_t &frame, const uint8_t *source) {
    if (!source || frame.width == 0 || frame.height == 0 || frame.width > frame.stride_bytes / 4) return nullptr;
    const size_t row_size = static_cast<size_t>(frame.width) * 4;
    constexpr size_t max_bytes = 32 * 1024 * 1024;
    if (frame.height > max_bytes / row_size) return nullptr;
    auto pixels = env->NewByteArray(static_cast<jsize>(row_size * frame.height));
    if (!pixels) return nullptr;
    for (uint32_t y = 0; y < frame.height; ++y) {
        env->SetByteArrayRegion(pixels, static_cast<jsize>(row_size * y), static_cast<jsize>(row_size),
            reinterpret_cast<const jbyte *>(source + static_cast<size_t>(frame.stride_bytes) * y));
    }
    return pixels;
}

extern "C" JNIEXPORT jbyteArray JNICALL RUNTIME_JNI(copyFrame)(JNIEnv *env, jobject, jlong handle) {
    const auto &playback = FromHandle(handle);
    return CopyRgbaFrame(env, playback.frame, playback.pixels.data());
}

extern "C" JNIEXPORT jbyteArray JNICALL RUNTIME_JNI(captureFrame)(
    JNIEnv *env, jobject, jlong handle, jintArray size) {
    auto &playback = FromHandle(handle);
    engine_frame_desc_t frame{};
    const auto *source = aether_runtime_playback_read_frame(playback.player.get(), nullptr, &frame);
    if (!source) return nullptr;
    // Capture may cross a game/movie transition before presentation does.
    // Refresh presentation once while keeping the queued surface frame intact.
    playback.refresh_frame = true;
    auto pixels = CopyRgbaFrame(env, frame, source);
    if (pixels) {
        const jint dimensions[] = {static_cast<jint>(frame.width), static_cast<jint>(frame.height)};
        env->SetIntArrayRegion(size, 0, 2, dimensions);
    }
    return pixels;
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(readFrame)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    engine_frame_desc_t next{};
    const auto *pixels = aether_runtime_playback_read_frame(playback.player.get(),
        playback.serial && !playback.refresh_frame ? &*playback.serial : nullptr, &next);
    if (pixels) {
        if (next.width > std::numeric_limits<int32_t>::max() ||
            next.height > std::numeric_limits<int32_t>::max()) return -1;
        try {
            playback.pixels.assign(pixels, pixels + static_cast<size_t>(next.stride_bytes) * next.height);
        } catch (const std::bad_alloc &) {
            return -1;
        }
        playback.serial = next.frame_serial;
        playback.refresh_frame = false;
        playback.frame = next;
        playback.pending_frame = true;
    }
    if (!playback.pending_frame) return 0;
    return (static_cast<jlong>(playback.frame.width) << 32u) | playback.frame.height;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(invalidateFrame)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    playback.pending_frame = playback.serial.has_value();
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(drawFrame)(
    JNIEnv *env, jobject, jlong handle, jobject surface) {
    auto &playback = FromHandle(handle);
    if (!playback.pending_frame) return false;
    const auto &frame = playback.frame;
    const bool posted = DrawSurfaceFrame(env, surface, frame.width, frame.height, frame.stride_bytes,
                                         playback.pixels.data());
    if (posted) playback.pending_frame = false;
    return posted;
}
