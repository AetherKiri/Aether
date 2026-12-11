#include "aether/native_host/xsystem_mods.h"

#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM_MODS
#include "aether/game_detection.h"
#include "mod_manager.h"

#include <filesystem>
#endif

#include <cstdlib>
#include <cstring>
#include <string_view>

namespace {
char *CopyResult(std::string_view result) {
    auto *buffer = static_cast<char *>(std::malloc(result.size() + 1));
    if (buffer) {
        std::memcpy(buffer, result.data(), result.size());
        buffer[result.size()] = '\0';
    }
    return buffer;
}

#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM_MODS
namespace fs = std::filesystem;
namespace detection = aether::game_detection;

bool SupportsRuntime(std::string_view runtime) {
#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM4
    if (runtime == "xsystem4") return true;
#endif
#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM35
    if (runtime == "xsystem35") return true;
#endif
    return false;
}

std::string GameRoot(const char *game_path, const char *runtime_hint) {
    if (!game_path || (runtime_hint && *runtime_hint && !SupportsRuntime(runtime_hint))) return {};

    auto directory = fs::u8path(game_path);
    while (directory.has_relative_path() && (directory.filename().empty() || directory.filename() == ".")) {
        directory = directory.parent_path();
    }
    std::error_code error;
    if (!directory.is_absolute() || !directory.has_relative_path() ||
        !fs::is_directory(fs::symlink_status(directory, error)) || error) return {};
    auto root = fs::canonical(directory, error);
    if (error || !root.has_relative_path()) return {};
    const auto path = root.u8string();
    const auto runtime = detection::Inspect(detection::DiskFiles(), path).engine;
    if (!SupportsRuntime(runtime) || (runtime_hint && *runtime_hint && runtime != runtime_hint)) return {};
    return path;
}
#endif
}

extern "C" bool aether_xsystem_mods_available([[maybe_unused]] const char *game_path,
                                             [[maybe_unused]] const char *runtime_hint) {
#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM_MODS
    try {
        return !GameRoot(game_path, runtime_hint).empty();
    } catch (...) {
        return false;
    }
#else
    return false;
#endif
}

extern "C" char *aether_xsystem_mods_run([[maybe_unused]] const char *game_path,
                                       [[maybe_unused]] const char *runtime_hint,
                                       [[maybe_unused]] const char *operation,
                                       [[maybe_unused]] const char *argument) {
#ifdef AETHER_NATIVE_HOST_WITH_XSYSTEM_MODS
    const std::string_view action = operation ? operation : "";
    if (action != "list" && action != "install" && action != "uninstall") {
        return CopyResult(R"({"ok":false,"error":"invalid_operation"})");
    }
    try {
        const auto root = GameRoot(game_path, runtime_hint);
        if (root.empty()) return CopyResult(R"({"ok":false,"error":"invalid_game"})");
        return CopyResult(aether::xsystem::mod_operation(root, operation, argument ? argument : ""));
    } catch (...) {
        return CopyResult(R"({"ok":false,"error":"io_failed"})");
    }
#else
    return CopyResult(R"({"ok":false,"error":"unsupported_platform"})");
#endif
}

extern "C" void aether_xsystem_mods_free(char *result) {
    std::free(result);
}
