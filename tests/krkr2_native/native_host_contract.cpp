#include "aether/native_host/runtime_session.h"

#include "engine_api.h"

#include <array>
#include <chrono>
#include <filesystem>
#include <iostream>
#include <string>

namespace {

void Require(bool condition, const std::string &message) {
    if (!condition) throw std::runtime_error(message);
}

void Check(engine_handle_t handle, engine_result_t result,
           const char *operation) {
    if (result == ENGINE_RESULT_OK) return;
    const char *last_error = engine_get_last_error(handle);
    throw std::runtime_error(std::string(operation) + " failed: " +
                             (last_error ? last_error : "unknown engine error"));
}

} // namespace

int main() try {
    using namespace aether::native_host;
    Require(SupportsRuntime("kirikiri"),
            "KiriKiri was not registered with the native host");
    Require(UseNativeSession("kirikiri", "Godot Native", false) &&
            UseNativeSession("kirikiri", "Godot Native", true) &&
            !UseNativeSession("kirikiri", "Godot", true),
            "KiriKiri automatic or explicit Godot selection failed");
    Require(UseNativeSession("kirikiri", "Native Session", false),
            "KiriKiri Native Session routing was rejected");

    const auto work = std::filesystem::temp_directory_path() /
        ("aether-krkr-agent-contract-" +
         std::to_string(std::chrono::steady_clock::now()
                            .time_since_epoch().count()));
    std::filesystem::create_directories(work);

    const std::string work_path = work.string();
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    desc.writable_path_utf8 = work_path.c_str();
    desc.cache_path_utf8 = work_path.c_str();

    RuntimeSession session;
    Check(nullptr, session.Create(desc), "RuntimeSession::Create");
    const engine_handle_t handle = session.handle();

    engine_diagnostic_config_t config{};
    config.struct_size = sizeof(config);
    config.enabled = 1;
    config.category_mask = ENGINE_DIAGNOSTIC_CATEGORY_ALL;
    config.max_events = 16;
    config.session_id_utf8 = "krkr-agent-contract";
    Check(handle, engine_set_diagnostic_config(handle, &config),
          "engine_set_diagnostic_config");

    uint64_t sequence = 0;
    Check(handle,
          engine_mark_diagnostic_event(handle, "native-host-contract", &sequence),
          "engine_mark_diagnostic_event");
    Require(sequence != 0, "diagnostic marker sequence was zero");

    std::array<char, 4096> events{};
    uint32_t bytes_written = 0;
    Check(handle,
          engine_drain_diagnostic_events(handle, events.data(), events.size(),
                                         &bytes_written),
          "engine_drain_diagnostic_events");
    const std::string event_text(events.data(), bytes_written);
    Require(event_text.find("native-host-contract") != std::string::npos,
            "KiriKiri diagnostic marker did not reach the native session");

    Check(handle, session.Close(), "RuntimeSession::Close");
    std::filesystem::remove_all(work);
    std::cout << "KiriKiri native host registration and diagnostics passed\n";
    return 0;
} catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    return 1;
}
