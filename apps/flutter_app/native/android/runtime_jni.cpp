#include "aether/native_host/game_cards.h"
#include "aether/native_host/game_render_settings.h"
#include "aether/native_host/game_text.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_playback.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/save_locations.h"
#include "aether/native_host/video_catalog.h"
#include "aether/native_host/xsystem_mods.h"
#include "frame_gpu.h"
#include "game_frame_enhancement_settings.h"
#include "surface_frame.h"
#include "tyrano_asar.h"

#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
#include "aether/native_host/archive_import.h"
#include "aether/native_host/save_exchange.h"
#include "tyrano_save_storage.h"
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
#if defined(AETHER_FLUTTER_ANDROID_RFVP)
#include "rfvp_runtime_provider.h"
#include <mutex>
#endif
#if defined(AETHER_FLUTTER_ANDROID_SIGLUS)
#include "android_siglus.h"
#endif

#include <jni.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <cstring>
#include <filesystem>
#include <limits>
#include <memory>
#include <new>
#include <optional>
#include <string>
#include <tuple>
#include <vector>

// Reuse the existing Android application context holder in engine_api.
extern "C" void Java_org_github_krkr2_aetherkiri_EngineBridge_nativeSetApplicationContext(
    JNIEnv *, jobject, jobject);

namespace {
namespace routing = aether::native_host;
namespace fs = std::filesystem;
using Json = nlohmann::json;

#if defined(AETHER_FLUTTER_ANDROID_RFVP)
void InitializeAndroidRfvp(JNIEnv *env, jobject application_context) {
    static std::mutex mutex;
    static jobject context = nullptr;
    std::lock_guard lock(mutex);
    if (context || !application_context) return;

    JavaVM *vm = nullptr;
    if (env->GetJavaVM(&vm) != JNI_OK) return;
    // RFVP's audio backend may keep the context through Activity recreation.
    // The generic engine JNI context holder is allowed to replace its own ref.
    const auto retained = env->NewGlobalRef(application_context);
    if (!retained) return;
    if (aether_rfvp_android_initialize(vm, retained)) {
        context = retained;
    } else {
        env->DeleteGlobalRef(retained);
    }
}
#endif

struct Playback {
    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
        player{aether_runtime_playback_create(), aether_runtime_playback_destroy};
    std::unique_ptr<aether_frame_output_renderer, decltype(&aether_frame_output_renderer_destroy)>
        renderer{aether_frame_output_renderer_create(), aether_frame_output_renderer_destroy};
    AndroidFrameGpu gpu;
    aether_frame_output_plan frame_plan{};
    std::optional<uint64_t> serial;
    engine_frame_desc_t frame{};
    std::vector<uint8_t> pixels;
    bool pending_frame = false;
    bool waiting_for_surface = false;
    bool frame_enhancement_requested = false;
    bool refresh_frame = false;
    std::optional<std::tuple<uint64_t, int32_t, int32_t>> published_text_input;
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

#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
jstring WriteArchiveReply(JNIEnv *env, char *reply) {
    std::unique_ptr<char, decltype(&aether_archive_free_result)> result(reply, aether_archive_free_result);
    if (!result) return nullptr;
    const auto json = Json::parse(result.get(), nullptr, false);
    return json.is_discarded() ? nullptr : WriteJson(env, json);
}
#endif

fs::path LaunchPath(std::string text) {
    if (text.find('\0') != text.npos) return {};
    std::replace(text.begin(), text.end(), '\\', '/');
    return fs::u8path(text);
}

fs::path ManagedLaunchRoot(const fs::path &requested, const fs::path &library) {
    if (!requested.is_absolute() || !library.is_absolute()) return {};
    std::error_code error;
    if (!fs::is_directory(fs::symlink_status(library, error)) || error) return {};
    const auto managed = fs::canonical(library, error);
    if (error) return {};
    auto relative = requested.lexically_relative(library);
    if (relative.empty() || *relative.begin() == "..") relative = requested.lexically_relative(managed);
    if (relative.empty()) return {};
    auto game = managed;
    for (const auto &part : relative) {
        if (part.empty() || part == "." || part == "..") return {};
        game /= part;
        if (!fs::is_directory(fs::symlink_status(game, error)) || error) return {};
    }
    return game;
}

routing::LaunchFileSelection ValidateManagedLaunchFile(const fs::path &root, const fs::path &path) {
    if (root.empty() || !path.is_absolute()) return {routing::LaunchReason::EntryOutsideGame, {}};
    auto selected = routing::ValidateGameLaunchFile(
        aether::game_detection::DiskFiles(), root.u8string(), path.u8string());
    if (selected.reason != routing::LaunchReason::None) return selected;

    const auto entry = root / fs::u8path(selected.relative);
    std::error_code error;
    const auto canonical = fs::canonical(entry, error);
    if (error) return {routing::LaunchReason::EntryMissing, {}};
    if (canonical != entry) return {routing::LaunchReason::EntryOutsideGame, {}};
    return selected;
}

fs::path ManagedLaunchDirectory(const fs::path &root, const fs::path &requested) {
    if (root.empty()) return {};
    if (requested.empty()) return root;
    if (!requested.is_absolute() || requested.lexically_normal() != requested) return {};
    const auto relative = requested.lexically_relative(root);
    if (relative.empty() || *relative.begin() == "..") return {};
    std::error_code error;
    if (fs::canonical(requested, error) != requested || error || !fs::is_directory(requested, error) || error) {
        return {};
    }
    return requested;
}

jstring WriteTextInput(JNIEnv *env, const aether_runtime_text_input_state &state) {
    return WriteJson(env, {
        {"revision", state.revision},
        {"imeActive", state.ime_active},
        {"attention", state.attention_point_valid},
        {"x", state.attention_point_valid ? state.attention_x : 0},
        {"y", state.attention_point_valid ? state.attention_y : 0},
        {"text", state.text_available ? Json(std::string(state.text_utf8, state.text_utf8_bytes)) : Json(nullptr)},
        {"canEdit", state.can_edit},
        {"selectionStart", state.selection_start},
        {"selectionEnd", state.selection_end},
    });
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

fs::path TyranoStorage(const fs::path &game, [[maybe_unused]] const fs::path &app_storage) {
    const auto savedata = game / "savedata";
    const auto bank = savedata / "tyranoscript";
    if (!EnsureDirectory(savedata) || !EnsureDirectory(bank)) return {};
    const auto save = bank / "local_storage.json";
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    std::error_code error;
    const bool empty = fs::is_empty(bank, error);
    if (error) return {};
    if (empty) {
        if (!app_storage.is_absolute()) return {};
        const auto user = fs::canonical(app_storage, error);
        if (error || !fs::is_directory(user, error)) return {};
        // Use the Activity's own storage and the canonical game path so the
        // exact Godot identity remains stable across Android path aliases.
        const auto locations = routing::ResolveSaveLocations({game, user, "tyranoscript"});
        if (!locations.restore_error.empty()) return {};
        const auto source = locations.migration_sources.find("main");
        if (source != locations.migration_sources.end() &&
            !routing::CommittedTyranoStorage(source->second).empty() &&
            routing::PrepareTyranoStorage(game, user) != save) return {};
    }
#endif
    for (const auto *name : {"local_storage.json", "local_storage.json.bak", "local_storage.json.new"}) {
        const auto status = fs::symlink_status(bank / name);
        if (status.type() != fs::file_type::not_found && !fs::is_regular_file(status)) return {};
    }
    return save;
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
#if defined(AETHER_FLUTTER_ANDROID_RFVP)
    InitializeAndroidRfvp(env, context);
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

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(createArchiveJob)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    return reinterpret_cast<jlong>(aether_archive_job_create());
#else
    return 0;
#endif
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(destroyArchiveJob)(JNIEnv *, jobject, [[maybe_unused]] jlong handle) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    aether_archive_job_destroy(reinterpret_cast<aether_archive_job *>(handle));
#endif
}

extern "C" JNIEXPORT jint JNICALL RUNTIME_JNI(archiveJobProgress)(JNIEnv *, jobject, [[maybe_unused]] jlong handle) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    return aether_archive_job_progress(reinterpret_cast<const aether_archive_job *>(handle));
#else
    return -1;
#endif
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(cancelArchiveJob)(JNIEnv *, jobject, [[maybe_unused]] jlong handle) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    aether_archive_job_cancel(reinterpret_cast<aether_archive_job *>(handle));
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(runArchiveJob)(
    [[maybe_unused]] JNIEnv *env, jobject, [[maybe_unused]] jlong handle,
    [[maybe_unused]] jbyteArray archive, [[maybe_unused]] jbyteArray destination,
    [[maybe_unused]] jbyteArray password) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    auto *job = reinterpret_cast<aether_archive_job *>(handle);
    const auto path = ReadUtf8(env, archive);
    const auto target = ReadUtf8(env, destination);
    const auto secret = ReadUtf8(env, password);
    if (!job || path.empty() || path.find('\0') != path.npos ||
        target.find('\0') != target.npos || secret.find('\0') != secret.npos) return nullptr;
    return WriteArchiveReply(env,
        destination ? aether_archive_job_extract(job, path.c_str(), target.c_str(), secret.c_str())
                    : aether_archive_job_inspect(job, path.c_str(), secret.c_str()));
#else
    return nullptr;
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(runArchiveJobTo)(
    [[maybe_unused]] JNIEnv *env, jobject, [[maybe_unused]] jlong handle,
    [[maybe_unused]] jbyteArray archive, [[maybe_unused]] jbyteArray destination,
    [[maybe_unused]] jbyteArray password, [[maybe_unused]] jbyteArray layout,
    [[maybe_unused]] jbyteArray conflict) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    auto *job = reinterpret_cast<aether_archive_job *>(handle);
    const auto path = ReadUtf8(env, archive);
    const auto target = ReadUtf8(env, destination);
    const auto secret = ReadUtf8(env, password);
    const auto mode = ReadUtf8(env, layout);
    const auto policy = ReadUtf8(env, conflict);
    if (!job || path.empty() || target.empty() || path.find('\0') != path.npos ||
        target.find('\0') != target.npos || secret.find('\0') != secret.npos ||
        (mode != "direct" && mode != "strip") ||
        (policy != "keep" && policy != "skip" && policy != "stop" && policy != "replace")) return nullptr;
    return WriteArchiveReply(env, aether_archive_job_extract_to(
        job, path.c_str(), target.c_str(), secret.c_str(), mode.c_str(), policy.c_str()));
#else
    return nullptr;
#endif
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(saveArchivesLinked)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    return true;
#else
    return false;
#endif
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(gameRenderScaling)(JNIEnv *env, jobject, jbyteArray game) {
    const auto path = ReadUtf8(env, game);
    if (path.find('\0') != path.npos) return nullptr;
    const auto scaling = aether_game_render_scaling(path.c_str());
    return scaling ? env->NewStringUTF(scaling) : nullptr;
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(gameRenderSettings)(JNIEnv *env, jobject, jbyteArray game) {
    const auto path = ReadUtf8(env, game);
    if (path.find('\0') != path.npos) return nullptr;
    return WriteJson(env, routing::GameRenderingSettingsJson(path.c_str()));
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(frameEnhancementCapabilities)(JNIEnv *env, jobject) {
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    const auto supported = [](const routing::GameFrameEnhancementSettings &settings) {
        return aether::frame_effects::PlanFrameEffects({1, 1}, {1, 1}, settings.kind, settings.mode,
                                                      settings.custom_chain).has_value();
    };
#else
    constexpr auto supported = nullptr;
#endif
    return WriteJson(env, routing::FrameEnhancementCapabilitiesJson(supported));
}

static jstring GameTextReply(JNIEnv *env, jbyteArray game, jbyteArray runtime, jbyteArray method,
                             jbyteArray value, jbyteArray application_storage) {
    const auto path = ReadUtf8(env, game);
    const auto hint = ReadUtf8(env, runtime);
    const auto action = ReadUtf8(env, method);
    const auto argument = ReadUtf8(env, value);
    const auto storage = ReadUtf8(env, application_storage);
    if (path.find('\0') != path.npos || hint.find('\0') != hint.npos ||
        action.find('\0') != action.npos || argument.find('\0') != argument.npos ||
        storage.find('\0') != storage.npos) {
        return WriteJson(env, {{"error", "text_file_access"}});
    }
    const auto reply = aether::native_host::GameTextInLibrary(path, hint, action, argument, std::filesystem::u8path(storage));
    const auto report = Json::parse(reply, nullptr, false);
    return report.is_object() ? WriteJson(env, report) : WriteJson(env, {{"error", "text_file_access"}});
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(gameText)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray runtime, jbyteArray method, jbyteArray value) {
    return GameTextReply(env, game, runtime, method, value, nullptr);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(gameTextInLibrary)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray runtime, jbyteArray method, jbyteArray value, jbyteArray storage) {
    return GameTextReply(env, game, runtime, method, value, storage);
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(xsystemModsAvailable)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray runtime) {
    const auto path = ReadUtf8(env, game);
    const auto hint = ReadUtf8(env, runtime);
    return path.find('\0') == path.npos && hint.find('\0') == hint.npos &&
           aether_xsystem_mods_available(path.c_str(), hint.c_str());
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(runXsystemMods)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray runtime, jbyteArray operation, jbyteArray argument) {
    const auto path = ReadUtf8(env, game);
    const auto hint = ReadUtf8(env, runtime);
    const auto action = ReadUtf8(env, operation);
    const auto value = ReadUtf8(env, argument);
    if (path.find('\0') != path.npos || hint.find('\0') != hint.npos ||
        action.find('\0') != action.npos || value.find('\0') != value.npos) {
        return WriteJson(env, {{"ok", false}, {"error", "invalid_argument"}});
    }
    std::unique_ptr<char, decltype(&aether_xsystem_mods_free)> report(
        aether_xsystem_mods_run(path.c_str(), hint.c_str(), action.c_str(), value.c_str()),
        aether_xsystem_mods_free);
    if (report) {
        const auto result = Json::parse(report.get(), nullptr, false);
        if (result.is_object()) return WriteJson(env, result);
    }
    return WriteJson(env, {{"ok", false}, {"error", "io_failed"}});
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

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(recoverLegacyMinoriSaves)(
    JNIEnv *env, jobject, jbyteArray game, jbyteArray legacy_root) {
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    std::unique_ptr<char, decltype(&aether_save_exchange_free)> report(aether_recover_minori_legacy_saves(
        ReadUtf8(env, game).c_str(), ReadUtf8(env, legacy_root).c_str()), aether_save_exchange_free);
    if (report) {
        const auto result = Json::parse(report.get(), nullptr, false);
        if (result.is_object()) return WriteJson(env, result);
    }
    return WriteJson(env, {{"error", "write_failed"}, {"count", 0}});
#else
    return WriteJson(env, {{"error", "save_location_unavailable"}, {"count", 0}});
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

static jstring InspectGame(JNIEnv *env, jbyteArray path, jboolean tyrano_available,
                           jboolean renpy_available, jbyteArray previous_runtime, jbyteArray startup_script) {
    try {
        const auto &sessions = routing::RegisterProviders();
        routing::LaunchCapabilities capabilities{routing::RegisteredLaunchProviders(), sessions, {}, true};
        if (tyrano_available) capabilities.dedicated_players.emplace_back("tyranoscript");
        if (renpy_available) capabilities.dedicated_players.emplace_back("renpy");
        const routing::LaunchEnvironment environment{
            aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto info = routing::InspectGameImport(environment, ReadUtf8(env, path),
            ReadUtf8(env, previous_runtime), ReadUtf8(env, startup_script));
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

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(inspect)(
    JNIEnv *env, jobject, jbyteArray path, jboolean tyrano_available, jboolean renpy_available,
    jbyteArray previous_runtime) {
    return InspectGame(env, path, tyrano_available, renpy_available, previous_runtime, nullptr);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(inspectWithStartupScript)(
    JNIEnv *env, jobject, jbyteArray path, jboolean tyrano_available, jboolean renpy_available,
    jbyteArray previous_runtime, jbyteArray startup_script) {
    return InspectGame(env, path, tyrano_available, renpy_available, previous_runtime, startup_script);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(launchFileOptions)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray library) {
    try {
        const auto root = ManagedLaunchRoot(LaunchPath(ReadUtf8(env, path)), LaunchPath(ReadUtf8(env, library)));
        if (!root.empty()) {
            routing::RegisterProviders();
            const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), {}, {}, {}, {}};
            auto options = routing::GameLaunchFileOptions(environment, root.u8string());
            options.suggestions.erase(
                std::remove_if(options.suggestions.begin(), options.suggestions.end(), [&](const std::string &file) {
                    return ValidateManagedLaunchFile(root, root / fs::u8path(file)).reason != routing::LaunchReason::None;
                }), options.suggestions.end());
            return WriteJson(env, {{"canSelect", options.can_select}, {"suggestions", options.suggestions},
                                   {"canSetStartupScript", options.can_set_startup_script}});
        }
    } catch (const std::exception &) {
    }
    return WriteJson(env, {{"canSelect", false}, {"suggestions", Json::array()}});
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(parseLegacyGameCards)(JNIEnv *env, jobject, jbyteArray data) {
    if (!data || env->GetArrayLength(data) > AETHER_GAME_CARDS_MAXIMUM_BYTES) return nullptr;
    const auto bytes = ReadUtf8(env, data);
    std::unique_ptr<char, decltype(&aether_game_cards_free_json)> result(
        aether_game_cards_parse_json(bytes.data(), bytes.size()), aether_game_cards_free_json);
    if (!result) return nullptr;
    const auto cards = Json::parse(result.get(), nullptr, false);
    return cards.is_array() ? WriteJson(env, cards) : nullptr;
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(validatePortableLaunchFile)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray library, jbyteArray relative) {
    try {
        const auto root = ManagedLaunchRoot(LaunchPath(ReadUtf8(env, path)), LaunchPath(ReadUtf8(env, library)));
        const auto entry = ReadUtf8(env, relative);
        if (!root.empty() && entry.find('\0') == entry.npos) {
            std::unique_ptr<char, decltype(&aether_game_cards_free_json)> result(
                aether_game_cards_validate_entry_json(root.u8string().c_str(), entry.c_str()),
                aether_game_cards_free_json);
            if (result) {
                const auto selection = Json::parse(result.get(), nullptr, false);
                if (selection.is_object()) return WriteJson(env, selection);
            }
        }
    } catch (const std::exception &) {
    }
    return WriteJson(env, {{"reason", routing::LaunchReasonName(routing::LaunchReason::EntryOutsideGame)},
                           {"launchFile", ""}});
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(validateLaunchFile)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray library, jbyteArray selected, jboolean suggestion) {
    routing::LaunchFileSelection selection{routing::LaunchReason::EntryOutsideGame, {}};
    try {
        const auto root = ManagedLaunchRoot(LaunchPath(ReadUtf8(env, path)), LaunchPath(ReadUtf8(env, library)));
        const auto candidate = LaunchPath(ReadUtf8(env, selected));
        if (!candidate.empty() && (!suggestion || !candidate.is_absolute())) {
            selection = ValidateManagedLaunchFile(root, suggestion ? root / candidate : candidate);
        }
    } catch (const std::exception &) {
    }
    return WriteJson(env, {{"reason", routing::LaunchReasonName(selection.reason)}, {"launchFile", selection.relative}});
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(launchFileEntries)(
    JNIEnv *env, jobject, jbyteArray path, jbyteArray library, jbyteArray directory) {
    try {
        const auto root = ManagedLaunchRoot(LaunchPath(ReadUtf8(env, path)), LaunchPath(ReadUtf8(env, library)));
        const auto requested = LaunchPath(ReadUtf8(env, directory));
        if (directory && requested.empty()) return nullptr;
        const auto current = ManagedLaunchDirectory(root, requested);
        if (current.empty()) return nullptr;

        auto entries = Json::array();
        for (const auto &child : fs::directory_iterator(current)) {
            std::error_code error;
            const auto status = child.symlink_status(error);
            if (error) continue;
            const bool folder = fs::is_directory(status);
            const auto name = child.path().filename().u8string();
            // A literal backslash cannot round-trip through the shared launch router.
            if (name.find('\\') != name.npos) continue;
            if (!folder && (!fs::is_regular_file(status) ||
                ValidateManagedLaunchFile(root, child.path()).reason != routing::LaunchReason::None)) continue;
            entries.push_back({{"name", name}, {"path", child.path().u8string()}, {"directory", folder}});
        }
        return WriteJson(env, {{"entries", entries}, {"directory", current.u8string()},
                               {"parent", current == root ? Json(nullptr) : Json(current.parent_path().u8string())}});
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

        const auto storage_root = fs::canonical(fs::u8path(writable));
#if defined(AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
        const auto saves = routing::PrepareAndroidRenpyStorage({root, storage_root, "renpy"});
        if (saves.empty()) return failure("storage_unavailable");
#else
        const auto locations = routing::ResolveSaveLocations({root, storage_root, "renpy"});
        if (!locations.restore_error.empty() || !locations.for_restore.count("main"))
            return failure("storage_unavailable");
        const auto &saves = locations.for_restore.at("main").root;
#endif
        const auto cache = routing::PrepareRuntimeGameCache(writable.c_str(), source.c_str(), managed.c_str());
        if (cache.empty()) return failure("session_unavailable");
        const auto parent = fs::u8path(cache) / "renpy";
        const auto session = parent / "session";
        if (!EnsureDirectory(parent) || !EnsureDirectory(session)) return failure("session_unavailable");
        return WriteJson(env, {{"root", root.u8string()}, {"game", game.u8string()},
            {"saves", saves.u8string()}, {"session", session.u8string()}});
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
        const auto save = TyranoStorage(root, fs::u8path(ReadUtf8(env, storage)));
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
    return playback && playback->player && playback->renderer ? reinterpret_cast<jlong>(playback.release()) : 0;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(destroy)(JNIEnv *, jobject, jlong handle) {
    delete &FromHandle(handle);
}

static jstring OpenWithEnhancement(
    JNIEnv *env, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime, jbyteArray plugin_load_mode,
    jbyteArray game_enhancement, jbyteArray app_enhancement, jbyteArray startup_script = nullptr) {
    auto *player = FromHandle(handle).player.get();
    const auto mode = ReadUtf8(env, plugin_load_mode);
    aether_runtime_playback_set_kirikiri_plugin_load_mode(
        player, mode.find('\0') == mode.npos ? mode.c_str() : nullptr);
    const auto script = ReadUtf8(env, startup_script);
    const bool started = aether_runtime_playback_open_game_with_startup_script(
        player, ReadUtf8(env, path).c_str(), ReadUtf8(env, selected).c_str(),
        ReadUtf8(env, app_storage).c_str(), ReadUtf8(env, font).c_str(), ReadUtf8(env, library).c_str(),
        ReadUtf8(env, previous_runtime).c_str(), nullptr, script.find('\0') == script.npos ? script.c_str() : nullptr);
    if (started) {
        auto enhancement = routing::ResolveGameFrameEnhancementSettings(
            aether_runtime_playback_game_render_config_root(player), ReadUtf8(env, game_enhancement).c_str(),
            ReadUtf8(env, app_enhancement).c_str());
        FromHandle(handle).frame_enhancement_requested = enhancement.Requested();
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
        FromHandle(handle).gpu.ConfigureEnhancement(std::move(enhancement.kind), std::move(enhancement.mode),
                                                  std::move(enhancement.custom_chain));
#endif
    }
    Json reply{{"started", started}};
    aether_runtime_launch_info route{};
    if (aether_runtime_playback_launch_info(player, &route)) {
        reply["route"] = {{"runtime", route.runtime}, {"host", route.host}, {"reason", route.reason}};
    }
#if defined(AETHER_FLUTTER_ANDROID_ARTEMIS)
    if (started && routing::AndroidPlaybackUsesArtemis(player)) reply["usesArtemis"] = true;
#endif
    if (const auto scaling = aether_runtime_playback_game_scaling(player)) reply["gameFileScaling"] = scaling;
    if (!started) reply["message"] = Error(player);
    return WriteJson(env, reply);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(open)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime) {
    return OpenWithEnhancement(env, handle, path, selected, app_storage, font, library, previous_runtime,
                               nullptr, nullptr, nullptr);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(openWithEnhancement)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime, jbyteArray game, jbyteArray app) {
    return OpenWithEnhancement(env, handle, path, selected, app_storage, font, library, previous_runtime,
                               nullptr, game, app);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(openWithPluginLoadMode)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime, jbyteArray plugin_load_mode,
    jbyteArray game, jbyteArray app) {
    return OpenWithEnhancement(env, handle, path, selected, app_storage, font, library, previous_runtime,
                               plugin_load_mode, game, app);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(openWithStartupScript)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library, jbyteArray previous_runtime, jbyteArray plugin_load_mode,
    jbyteArray game, jbyteArray app, jbyteArray startup_script) {
    return OpenWithEnhancement(env, handle, path, selected, app_storage, font, library, previous_runtime,
                               plugin_load_mode, game, app, startup_script);
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(setOutputSampling)(
    JNIEnv *env, jobject, jlong handle, jbyteArray scaling_override, jbyteArray default_scaling) {
    aether_runtime_playback_set_output_sampling(FromHandle(handle).player.get(),
        ReadUtf8(env, scaling_override).c_str(), ReadUtf8(env, default_scaling).c_str());
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(setOutputResolution)(
    JNIEnv *env, jobject, jlong handle, jbyteArray resolution_override, jbyteArray default_resolution) {
    aether_runtime_playback_set_output_resolution(FromHandle(handle).player.get(),
        ReadUtf8(env, resolution_override).c_str(), ReadUtf8(env, default_resolution).c_str());
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(setOutputViewport)(
    JNIEnv *, jobject, jlong handle, jint width, jint height) {
    if (width < 0 || height < 0) return;
    auto &playback = FromHandle(handle);
    aether_runtime_playback_set_output_viewport(playback.player.get(),
        {static_cast<uint32_t>(width), static_cast<uint32_t>(height)});
    // A viewport change can arrive while the game is paused on an unchanged serial.
    playback.pending_frame = playback.serial.has_value();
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
    jdouble y, jdouble delta_x, jdouble delta_y, jint button, jint pointer, jint modifiers,
    jboolean cancelled) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = type;
    event.key_code = key;
    event.unicode_codepoint = unicode;
    event.x = x;
    event.y = y;
    event.delta_x = delta_x;
    event.delta_y = delta_y;
    event.button = button;
    event.pointer_id = pointer;
    event.modifiers = modifiers;
    if (cancelled) event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    aether_runtime_playback_input(FromHandle(handle).player.get(), &event);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(textInputChange)(JNIEnv *env, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    aether_runtime_text_input_state state{};
    if (!aether_runtime_playback_get_text_input(playback.player.get(), &state)) return nullptr;

    // Geometry can change without invalidating an edit in progress.
    const auto snapshot = std::make_tuple(state.revision, state.attention_point_valid ? state.attention_x : 0,
                                          state.attention_point_valid ? state.attention_y : 0);
    if (playback.published_text_input == snapshot) return nullptr;
    auto json = WriteTextInput(env, state);
    if (json) playback.published_text_input = snapshot;
    return json;
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(xsystemModifier)(
    JNIEnv *env, jobject, jlong handle, jbyteArray operation, jbyteArray payload, jbyteArray profile) {
    if (!handle) return nullptr;
    const auto action = ReadUtf8(env, operation);
    const auto argument = ReadUtf8(env, payload);
    const auto id = ReadUtf8(env, profile);
    if (action.find('\0') != action.npos || argument.find('\0') != argument.npos || id.find('\0') != id.npos)
        return nullptr;
    const char *snapshot = nullptr;
    const bool ok = aether_runtime_playback_xsystem_modifier(FromHandle(handle).player.get(),
        action.c_str(), argument.c_str(), id.c_str(), &snapshot);
    auto reply = Json{{"ok", ok}};
    if (ok && snapshot) {
        auto state = Json::parse(snapshot, nullptr, false);
        if (state.is_object()) reply["state"] = std::move(state);
    }
    return WriteJson(env, reply);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(editText)(
    JNIEnv *env, jobject, jlong handle, jlong revision, jint replace_start, jint replace_end,
    jbyteArray replacement, jint selection_start, jint selection_end) {
    auto *player = FromHandle(handle).player.get();
    const auto text = ReadUtf8(env, replacement);
    const aether_runtime_text_edit edit{static_cast<uint64_t>(revision), replace_start, replace_end,
                                       text.data(), text.size(), selection_start, selection_end};
    aether_runtime_text_input_state state{};
    if (!aether_runtime_playback_edit_text(player, &edit) ||
        !aether_runtime_playback_get_text_input(player, &state)) return nullptr;
    return WriteTextInput(env, state);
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
    playback.frame_plan = aether_runtime_playback_output_plan(playback.player.get(),
        {playback.frame.width, playback.frame.height});
    return (static_cast<jlong>(playback.frame.width) << 32u) | playback.frame.height;
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(outputSize)(JNIEnv *, jobject, jlong handle) {
    const auto output = FromHandle(handle).frame_plan.output;
    return (static_cast<jlong>(output.width) << 32u) | output.height;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(invalidateFrame)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    playback.pending_frame = playback.serial.has_value();
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(releaseFrameSurface)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    playback.gpu.ReleaseSurface();
    playback.pending_frame = playback.serial.has_value();
}

// 0 = waiting or failed, 1 = ordinary frame, 2 = enhancement active, 3 = requested enhancement fell back.
static jint DrawFrameStatus(JNIEnv *env, jlong handle, jobject surface) {
    auto &playback = FromHandle(handle);
    playback.waiting_for_surface = false;
    if (!playback.pending_frame) return false;
    const auto &frame = playback.frame;
    const aether_frame_output_source source{
        playback.pixels.data(), playback.pixels.size(), frame.stride_bytes, {frame.width, frame.height}};
    const auto plan = playback.frame_plan;
    bool enhanced = false;
    const auto gpu = playback.gpu.Draw(env, surface, source, plan, &enhanced);
    if (gpu == AndroidFrameGpu::Result::wait_for_surface) {
        playback.waiting_for_surface = true;
        return false;
    }
    bool posted = gpu == AndroidFrameGpu::Result::posted;
    if (!posted) {
        playback.gpu.Disconnect();
        posted = PostSurfaceFrame(env, surface, plan.output, [&](const aether_frame_output_target &target) {
            return aether_frame_output_render(playback.renderer.get(), &source, &target, plan, 0);
        });
    }
    if (!posted) return 0;
    playback.pending_frame = false;
    if (!playback.frame_enhancement_requested) return 1;
    return enhanced ? 2 : 3;
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(drawFrame)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    return DrawFrameStatus(env, handle, surface) != 0;
}

extern "C" JNIEXPORT jint JNICALL RUNTIME_JNI(drawFrameStatus)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    return DrawFrameStatus(env, handle, surface);
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(waitingForSurface)(JNIEnv *, jobject, jlong handle) {
    return FromHandle(handle).waiting_for_surface;
}
