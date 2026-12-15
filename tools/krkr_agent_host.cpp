#include "aether/native_host/runtime_session.h"

#include "engine_api.h"
#include "engine_options.h"
#include "ScriptMgnIntf.h"
#include "tjs.h"
#include "tjsError.h"
#include "krkr_dap_server.h"
#include "AccessibilityTree.h"
#include "DrawDevice.h"
#include "HostWindow.h"
#include "LayerIntf.h"
#include "WindowIntf.h"
#include "WindowImpl.h"

#include <nlohmann/json.hpp>
#include <spdlog/sinks/stdout_color_sinks.h>
#include <spdlog/spdlog.h>
#include <zlib.h>

#include <algorithm>
#include <array>
#include <charconv>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

using Json = nlohmann::json;
namespace fs = std::filesystem;
using aether::native_host::RuntimeSession;

constexpr uint32_t kSurfaceWidth = 1280;
constexpr uint32_t kSurfaceHeight = 720;
constexpr uint32_t kMaxFrameBytes = 256u * 1024u * 1024u;
constexpr size_t kMaxTextBytes = 4096;
constexpr uint32_t kMaxWaitFrames = 10000;

uint64_t MonotonicMicros() {
    return static_cast<uint64_t>(std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count());
}

void Check(engine_handle_t handle, engine_result_t result,
           const std::string &operation) {
    if (result == ENGINE_RESULT_OK) return;
    const char *last_error = engine_get_last_error(handle);
    throw std::runtime_error(operation + " failed (" +
        std::to_string(static_cast<int>(result)) + "): " +
        (last_error ? last_error : "unknown engine error"));
}

std::string EvaluateTjsExpressionOnOwnerThread(const std::string &expression) {
    if (expression.empty() || expression.size() > 65536) {
        throw std::runtime_error("TJS expression must contain 1 to 65536 UTF-8 bytes");
    }
    if (TVPGetScriptEngine() == nullptr) {
        throw std::runtime_error("TJS runtime is not active");
    }
    tTJSVariant result;
    try {
        TVPExecuteExpression(ttstr(expression), &result);
    } catch (const TJS::eTJSError &error) {
        throw std::runtime_error("TJS expression: " + error.GetMessage().AsStdString());
    }
    return ttstr(result).AsStdString();
}

void ConfigureLoggingForStdioProtocol() {
    const auto ensure_stderr_logger = [](const char *name) {
        if (auto logger = spdlog::get(name)) return logger;
        return spdlog::stderr_color_mt(name);
    };
    const auto core = ensure_stderr_logger("core");
    ensure_stderr_logger("tjs2");
    ensure_stderr_logger("plugin");
    spdlog::set_default_logger(core);
}

void AppendBigEndian(std::vector<uint8_t> &output, uint32_t value) {
    output.push_back(static_cast<uint8_t>((value >> 24u) & 0xffu));
    output.push_back(static_cast<uint8_t>((value >> 16u) & 0xffu));
    output.push_back(static_cast<uint8_t>((value >> 8u) & 0xffu));
    output.push_back(static_cast<uint8_t>(value & 0xffu));
}

void AppendPngChunk(std::vector<uint8_t> &png, const char type[4],
                    const uint8_t *data, size_t size) {
    if (size > std::numeric_limits<uint32_t>::max() ||
        size > std::numeric_limits<uInt>::max()) {
        throw std::runtime_error("PNG chunk is too large");
    }
    AppendBigEndian(png, static_cast<uint32_t>(size));
    const size_t crc_start = png.size();
    png.insert(png.end(), type, type + 4);
    if (size != 0) png.insert(png.end(), data, data + size);
    uLong checksum = crc32(0L, Z_NULL, 0);
    checksum = crc32(checksum, png.data() + crc_start,
                     static_cast<uInt>(4u + size));
    AppendBigEndian(png, static_cast<uint32_t>(checksum));
}

void WritePng(const fs::path &path, const engine_frame_desc_t &frame,
              const std::vector<uint8_t> &rgba) {
    if (frame.width == 0 || frame.height == 0 ||
        frame.width > 32768u || frame.height > 32768u) {
        throw std::runtime_error("frame dimensions are invalid");
    }
    const size_t row_bytes = static_cast<size_t>(frame.width) * 4u;
    if (frame.stride_bytes < row_bytes) {
        throw std::runtime_error("frame stride is smaller than its RGBA row");
    }
    const size_t source_size = static_cast<size_t>(frame.stride_bytes) * frame.height;
    const size_t filtered_row_bytes = row_bytes + 1u;
    if (source_size > kMaxFrameBytes ||
        filtered_row_bytes > std::numeric_limits<size_t>::max() / frame.height ||
        filtered_row_bytes * frame.height > kMaxFrameBytes) {
        throw std::runtime_error("frame exceeds the 256 MiB capture limit");
    }
    if (rgba.size() < source_size) {
        throw std::runtime_error("frame readback returned fewer bytes than expected");
    }

    std::vector<uint8_t> filtered;
    filtered.reserve(filtered_row_bytes * frame.height);
    for (uint32_t y = 0; y < frame.height; ++y) {
        filtered.push_back(0);
        const uint8_t *row = rgba.data() + static_cast<size_t>(y) * frame.stride_bytes;
        filtered.insert(filtered.end(), row, row + row_bytes);
    }

    uLongf compressed_size = compressBound(static_cast<uLong>(filtered.size()));
    std::vector<uint8_t> compressed(static_cast<size_t>(compressed_size));
    const int compression_result = compress2(
        compressed.data(), &compressed_size, filtered.data(),
        static_cast<uLong>(filtered.size()), Z_BEST_SPEED);
    if (compression_result != Z_OK) {
        throw std::runtime_error("PNG image compression failed");
    }
    compressed.resize(static_cast<size_t>(compressed_size));

    std::vector<uint8_t> png{137, 80, 78, 71, 13, 10, 26, 10};
    std::vector<uint8_t> header;
    header.reserve(13);
    AppendBigEndian(header, frame.width);
    AppendBigEndian(header, frame.height);
    header.insert(header.end(), {8, 6, 0, 0, 0});
    AppendPngChunk(png, "IHDR", header.data(), header.size());
    AppendPngChunk(png, "IDAT", compressed.data(), compressed.size());
    AppendPngChunk(png, "IEND", nullptr, 0);

    std::ofstream output(path, std::ios::binary);
    if (!output || !output.write(reinterpret_cast<const char *>(png.data()),
                                 static_cast<std::streamsize>(png.size()))) {
        throw std::runtime_error("could not write frame PNG: " + path.string());
    }
}

std::vector<uint32_t> DecodeUtf8(const std::string &text) {
    if (text.size() > kMaxTextBytes) {
        throw std::runtime_error("text exceeds the 4096-byte input limit");
    }
    std::vector<uint32_t> codepoints;
    for (size_t i = 0; i < text.size();) {
        const auto lead = static_cast<uint8_t>(text[i]);
        uint32_t codepoint = 0;
        size_t count = 0;
        uint32_t minimum = 0;
        if (lead <= 0x7fu) {
            codepoint = lead;
            count = 1;
        } else if ((lead & 0xe0u) == 0xc0u) {
            codepoint = lead & 0x1fu;
            count = 2;
            minimum = 0x80u;
        } else if ((lead & 0xf0u) == 0xe0u) {
            codepoint = lead & 0x0fu;
            count = 3;
            minimum = 0x800u;
        } else if ((lead & 0xf8u) == 0xf0u) {
            codepoint = lead & 0x07u;
            count = 4;
            minimum = 0x10000u;
        } else {
            throw std::runtime_error("text is not valid UTF-8");
        }
        if (i + count > text.size()) {
            throw std::runtime_error("text ends in an incomplete UTF-8 sequence");
        }
        for (size_t j = 1; j < count; ++j) {
            const auto continuation = static_cast<uint8_t>(text[i + j]);
            if ((continuation & 0xc0u) != 0x80u) {
                throw std::runtime_error("text is not valid UTF-8");
            }
            codepoint = (codepoint << 6u) | (continuation & 0x3fu);
        }
        if ((count > 1 && codepoint < minimum) || codepoint > 0x10ffffu ||
            (codepoint >= 0xd800u && codepoint <= 0xdfffu)) {
            throw std::runtime_error("text contains an invalid Unicode scalar");
        }
        codepoints.push_back(codepoint);
        i += count;
    }
    return codepoints;
}

class AgentHost final {
public:
    AgentHost(fs::path game_root, fs::path state_dir, fs::path output_dir,
              std::string startup_script, bool repl_enabled,
              std::optional<uint16_t> dap_port)
        : game_root_(std::move(game_root)), state_dir_(std::move(state_dir)),
          output_dir_(std::move(output_dir)),
          startup_script_(std::move(startup_script)),
          repl_enabled_(repl_enabled) {
        if (game_root_.empty() || !fs::exists(game_root_)) {
            throw std::runtime_error("game root does not exist");
        }
        fs::create_directories(state_dir_);
        fs::create_directories(state_dir_ / "cache");
        fs::create_directories(output_dir_);

        engine_create_desc_t desc{};
        desc.struct_size = sizeof(desc);
        desc.api_version = ENGINE_API_VERSION;
        const std::string writable = state_dir_.string();
        const std::string cache = (state_dir_ / "cache").string();
        desc.writable_path_utf8 = writable.c_str();
        desc.cache_path_utf8 = cache.c_str();
        Check(nullptr, session_.Create(desc), "engine_create");
        handle_ = session_.handle();

        SetOption("runtime", "kirikiri");
        SetOption(ENGINE_OPTION_RENDERER, ENGINE_RENDERER_DEBUG_CPU);
        SetOption("input_trace", "1");
        Check(handle_, engine_set_surface_size(handle_, kSurfaceWidth, kSurfaceHeight),
              "engine_set_surface_size");
        EnableDiagnostics();
        if (dap_port.has_value()) {
            dap_server_ = std::make_unique<KrkrDapServer>(
                *dap_port, EvaluateTjsExpressionOnOwnerThread);
        }

        const std::string root = game_root_.string();
        const char *script = startup_script_.empty() ? nullptr : startup_script_.c_str();
        Check(handle_, engine_open_game_async(handle_, root.c_str(), script),
              "engine_open_game_async");
        WaitForStartup();
        Tick(1, 16);
    }

    Json Ready() {
        return Json{
            {"type", "ready"},
            {"ok", true},
            {"runtime", "kirikiri"},
            {"dap_port", dap_server_ ? Json(dap_server_->port()) : Json()},
            {"surface", {{"width", kSurfaceWidth}, {"height", kSurfaceHeight}}},
            {"startup_logs", DrainStartupLogs()},
            {"plugin_debug", PluginDebugInfo()},
            {"observation", Observe()},
        };
    }

    Json Handle(const Json &request, bool &quit) {
        Json id = request.is_object() && request.contains("id")
            ? request["id"] : Json();
        try {
            if (!request.is_object()) {
                throw std::runtime_error("request must be a JSON object");
            }
            const std::string action = request.at("action").get<std::string>();
            Json action_result = Json::object();
            if (action == "quit") {
                quit = true;
                return Json{{"id", id}, {"action", action}, {"ok", true}};
            }
            ++command_sequence_;
            const std::string marker = "agent-command-" + std::to_string(command_sequence_);
            uint64_t marker_sequence = 0;
            Check(handle_, engine_mark_diagnostic_event(
                handle_, marker.c_str(), &marker_sequence),
                "engine_mark_diagnostic_event");

            if (action == "observe") {
                // The current frame is observed without advancing the game.
            } else if (action == "tick" || action == "wait") {
                const uint32_t frames = ReadCount(request, "frames", 1, kMaxWaitFrames);
                const uint32_t delta_ms = ReadCount(request, "delta_ms", 16, 1000);
                Tick(frames, delta_ms);
            } else if (action == "click") {
                const double x = ReadCoordinate(request, "x", kSurfaceWidth);
                const double y = ReadCoordinate(request, "y", kSurfaceHeight);
                SendPointer(ENGINE_INPUT_EVENT_POINTER_MOVE, x, y);
                SendPointer(ENGINE_INPUT_EVENT_POINTER_DOWN, x, y);
                SendPointer(ENGINE_INPUT_EVENT_POINTER_UP, x, y);
                Tick(1, 16);
            } else if (action == "press_key") {
                const int32_t key_code = ReadInteger(request, "key_code", 0, 255);
                const int32_t modifiers = ReadInteger(request, "modifiers", 0, 0x7fffffff);
                SendKey(ENGINE_INPUT_EVENT_KEY_DOWN, key_code, modifiers);
                SendKey(ENGINE_INPUT_EVENT_KEY_UP, key_code, modifiers);
                Tick(1, 16);
            } else if (action == "text") {
                const auto codepoints = DecodeUtf8(request.at("text").get<std::string>());
                for (const uint32_t codepoint : codepoints) SendText(codepoint);
                if (!codepoints.empty()) Tick(1, 16);
            } else if (action == "a11y_tree") {
                action_result["accessibility_tree"] = AccessibilityTree();
            } else if (action == "scroll") {
                const double x = ReadCoordinate(request, "x", kSurfaceWidth);
                const double y = ReadCoordinate(request, "y", kSurfaceHeight);
                const double delta_x = ReadFiniteNumber(request, "delta_x");
                const double delta_y = ReadFiniteNumber(request, "delta_y");
                SendScroll(x, y, delta_x, delta_y);
                Tick(1, 16);
            } else if (action == "repl") {
                action_result["repl_result"] = RunRepl(request);
                Tick(1, 16);
            } else {
                throw std::runtime_error("unsupported action: " + action);
            }

            Json response{
                {"id", id},
                {"action", action},
                {"ok", true},
                {"marker_sequence", marker_sequence},
                {"observation", Observe()},
                {"plugin_debug", PluginDebugInfo()},
                {"diagnostics", DrainDiagnostics()},
                {"startup_logs", DrainStartupLogs()},
            };
            response.update(action_result);
            return response;
        } catch (const std::exception &error) {
            return Json{{"id", id}, {"ok", false}, {"error", error.what()}};
        }
    }

    Json AccessibilityTree() {
        Json windows = Json::array();
        tTJSNI_Window *window = TVPGetHostWindow();
        if (window == nullptr) return Json{{"windows", std::move(windows)}};

        tTJSNI_BaseLayer *primary = window->GetDrawDevice() != nullptr
            ? window->GetDrawDevice()->GetPrimaryLayer() : nullptr;
        tTVPLayerManager *manager = primary != nullptr ? primary->GetManager() : nullptr;
        Json tree;
        if (manager != nullptr) {
            tree = Json::parse(TVPBuildLayerAccessibilityTreeJson(manager));
        } else {
            std::string label = "KiriKiri window";
            uint32_t width = kSurfaceWidth;
            uint32_t height = kSurfaceHeight;
            bool visible = true;
            iTJSDispatch2 *dispatch = window->GetWindowDispatch();
            if (dispatch != nullptr) {
                tTJSVariant value;
                if (TJS_SUCCEEDED(dispatch->PropGet(0, TJS_W("caption"), nullptr,
                                                    &value, dispatch)) &&
                    value.Type() != tvtVoid) {
                    const std::string caption = ttstr(value).AsStdString();
                    if (!caption.empty()) label = caption;
                }
                if (TJS_SUCCEEDED(dispatch->PropGet(0, TJS_W("width"), nullptr,
                                                    &value, dispatch)) &&
                    value.Type() != tvtVoid && static_cast<tjs_int>(value) > 0)
                    width = static_cast<uint32_t>(static_cast<tjs_int>(value));
                if (TJS_SUCCEEDED(dispatch->PropGet(0, TJS_W("height"), nullptr,
                                                    &value, dispatch)) &&
                    value.Type() != tvtVoid && static_cast<tjs_int>(value) > 0)
                    height = static_cast<uint32_t>(static_cast<tjs_int>(value));
                if (TJS_SUCCEEDED(dispatch->PropGet(0, TJS_W("visible"), nullptr,
                                                    &value, dispatch)) &&
                    value.Type() != tvtVoid)
                    visible = static_cast<bool>(value);
                dispatch->Release();
            }
            tree = Json{
                {"root", "window-0"},
                {"nodes", Json::array({Json{
                    {"id", "window-0"}, {"parent", nullptr},
                    {"children", Json::array()}, {"role", "window"},
                    {"label", label}, {"name", label},
                    {"bounds", {{"x", 0}, {"y", 0},
                                 {"width", width}, {"height", height}}},
                    {"visible", visible}, {"enabled", true},
                    {"actionOwner", false},
                }})},
            };
        }
        windows.push_back(Json{{"window_index", 0}, {"tree", std::move(tree)}});
        return Json{{"windows", std::move(windows)}};
    }

private:
    void SetOption(const char *key, const char *value) {
        engine_option_t option{};
        option.key_utf8 = key;
        option.value_utf8 = value;
        Check(handle_, engine_set_option(handle_, &option), "engine_set_option");
    }

    void EnableDiagnostics() {
        engine_diagnostic_config_t config{};
        config.struct_size = sizeof(config);
        config.enabled = 1;
        config.category_mask = ENGINE_DIAGNOSTIC_CATEGORY_ALL;
        config.max_events = 256;
        config.host_monotonic_origin_us = MonotonicMicros();
        config.session_id_utf8 = "krkr-agent-host";
        Check(handle_, engine_set_diagnostic_config(handle_, &config),
              "engine_set_diagnostic_config");
    }

    void WaitForStartup() {
        constexpr auto timeout = std::chrono::minutes(5);
        const auto deadline = std::chrono::steady_clock::now() + timeout;
        while (std::chrono::steady_clock::now() < deadline) {
            uint32_t state = ENGINE_STARTUP_STATE_IDLE;
            Check(handle_, engine_get_startup_state(handle_, &state),
                  "engine_get_startup_state");
            if (state == ENGINE_STARTUP_STATE_SUCCEEDED) return;
            if (state == ENGINE_STARTUP_STATE_FAILED) {
                const auto logs = DrainStartupLogs();
                std::string detail = engine_get_last_error(handle_)
                    ? engine_get_last_error(handle_) : "startup failed";
                for (const auto &line : logs) detail += "\n" + line;
                throw std::runtime_error(detail);
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
        throw std::runtime_error("game startup timed out after five minutes");
    }

    std::vector<std::string> DrainStartupLogs() {
        std::array<char, 65536> buffer{};
        uint32_t bytes_written = 0;
        Check(handle_, engine_drain_startup_logs(handle_, buffer.data(),
              static_cast<uint32_t>(buffer.size()), &bytes_written),
              "engine_drain_startup_logs");
        std::vector<std::string> lines;
        std::string pending(buffer.data(), bytes_written);
        size_t start = 0;
        while (start < pending.size()) {
            const size_t end = pending.find('\n', start);
            lines.push_back(pending.substr(start, end == std::string::npos
                ? std::string::npos : end - start));
            if (end == std::string::npos) break;
            start = end + 1;
        }
        return lines;
    }

    Json DrainDiagnostics() {
        std::vector<char> buffer(1024u * 1024u);
        uint32_t bytes_written = 0;
        Check(handle_, engine_drain_diagnostic_events(
            handle_, buffer.data(), static_cast<uint32_t>(buffer.size()),
            &bytes_written), "engine_drain_diagnostic_events");
        Json events = Json::array();
        std::string payload(buffer.data(), bytes_written);
        size_t start = 0;
        while (start < payload.size()) {
            const size_t end = payload.find('\n', start);
            const std::string line = payload.substr(start, end == std::string::npos
                ? std::string::npos : end - start);
            if (!line.empty()) events.push_back(Json::parse(line));
            if (end == std::string::npos) break;
            start = end + 1;
        }
        return events;
    }

    Json RunRepl(const Json &request) {
        if (!repl_enabled_) {
            throw std::runtime_error("TJS REPL is disabled; relaunch with --enable-repl");
        }
        const std::string code = request.at("code").get<std::string>();
        if (code.empty() || code.size() > 65536) {
            throw std::runtime_error("REPL code must contain 1 to 65536 UTF-8 bytes");
        }
        const std::string mode = request.value("mode", "expression");
        if (mode != "expression" && mode != "script") {
            throw std::runtime_error("REPL mode must be 'expression' or 'script'");
        }
        if (TVPGetScriptEngine() == nullptr) {
            throw std::runtime_error("TJS runtime is not active");
        }

        std::string value;
        if (mode == "expression") {
            value = EvaluateTjsExpressionOnOwnerThread(code);
        } else {
            tTJSVariant result;
            try {
                TVPExecuteScript(ttstr(code), &result);
            } catch (const TJS::eTJSError &error) {
                throw std::runtime_error("TJS REPL: " + error.GetMessage().AsStdString());
            }
            value = ttstr(result).AsStdString();
        }
        const bool truncated = value.size() > 65536;
        if (truncated) value.resize(65536);
        return Json{
            {"mode", mode},
            {"value", std::move(value)},
            {"truncated", truncated},
        };
    }

    Json PluginDebugInfo() {
        std::vector<char> buffer(65536);
        uint32_t bytes_written = 0;
        Check(handle_, engine_get_plugin_debug_info(
            handle_, buffer.data(), static_cast<uint32_t>(buffer.size()),
            &bytes_written), "engine_get_plugin_debug_info");
        return Json::parse(std::string(buffer.data(), bytes_written));
    }

    Json Observe() {
        engine_frame_desc_t frame{};
        frame.struct_size = sizeof(frame);
        Check(handle_, engine_get_frame_desc(handle_, &frame),
              "engine_get_frame_desc");
        const size_t pixels_size = static_cast<size_t>(frame.stride_bytes) * frame.height;
        if (pixels_size == 0 || pixels_size > kMaxFrameBytes) {
            throw std::runtime_error("frame readback size is invalid");
        }
        std::vector<uint8_t> rgba(pixels_size);
        Check(handle_, engine_read_frame_rgba(handle_, rgba.data(), rgba.size()),
              "engine_read_frame_rgba");

        const fs::path image_path = output_dir_ /
            ("frame-" + std::to_string(capture_sequence_++) + ".png");
        WritePng(image_path, frame, rgba);
        return Json{
            {"frame_serial", frame.frame_serial},
            {"width", frame.width},
            {"height", frame.height},
            {"pixel_format", frame.pixel_format},
            {"image_path", fs::absolute(image_path).string()},
        };
    }

    static uint32_t ReadCount(const Json &request, const char *key,
                              uint32_t fallback, uint32_t maximum) {
        const auto found = request.find(key);
        if (found == request.end()) return fallback;
        if (!found->is_number_integer()) {
            throw std::runtime_error(std::string(key) + " must be an integer");
        }
        const int64_t value = found->get<int64_t>();
        if (value < 1 || static_cast<uint64_t>(value) > maximum) {
            throw std::runtime_error(std::string(key) + " is out of range");
        }
        return static_cast<uint32_t>(value);
    }

    static int32_t ReadInteger(const Json &request, const char *key,
                               int32_t minimum, int32_t maximum) {
        const auto found = request.find(key);
        if (found == request.end() || !found->is_number_integer()) {
            throw std::runtime_error(std::string(key) + " must be an integer");
        }
        const int64_t value = found->get<int64_t>();
        if (value < minimum || value > maximum) {
            throw std::runtime_error(std::string(key) + " is out of range");
        }
        return static_cast<int32_t>(value);
    }

    static double ReadFiniteNumber(const Json &request, const char *key) {
        const auto found = request.find(key);
        if (found == request.end() || !found->is_number()) {
            throw std::runtime_error(std::string(key) + " must be numeric");
        }
        const double value = found->get<double>();
        if (!std::isfinite(value)) {
            throw std::runtime_error(std::string(key) + " must be finite");
        }
        return value;
    }

    static double ReadCoordinate(const Json &request, const char *key,
                                 uint32_t extent) {
        const double value = ReadFiniteNumber(request, key);
        if (value < 0.0 || value >= static_cast<double>(extent)) {
            throw std::runtime_error(std::string(key) + " is outside the engine surface");
        }
        return value;
    }

    void SendEvent(engine_input_event_t event) {
        event.struct_size = sizeof(event);
        event.timestamp_micros = MonotonicMicros();
        Check(handle_, engine_send_input(handle_, &event), "engine_send_input");
    }

    void SendPointer(uint32_t type, double x, double y) {
        engine_input_event_t event{};
        event.type = type;
        event.x = x;
        event.y = y;
        event.pointer_id = 0;
        event.button = 0;
        SendEvent(event);
    }

    void SendKey(uint32_t type, int32_t key_code, int32_t modifiers) {
        engine_input_event_t event{};
        event.type = type;
        event.key_code = key_code;
        event.modifiers = modifiers;
        SendEvent(event);
    }

    void SendText(uint32_t codepoint) {
        engine_input_event_t event{};
        event.type = ENGINE_INPUT_EVENT_TEXT_INPUT;
        event.unicode_codepoint = codepoint;
        SendEvent(event);
    }

    void SendScroll(double x, double y, double delta_x, double delta_y) {
        engine_input_event_t event{};
        event.type = ENGINE_INPUT_EVENT_POINTER_SCROLL;
        event.x = x;
        event.y = y;
        event.delta_x = delta_x;
        event.delta_y = delta_y;
        event.pointer_id = 0;
        SendEvent(event);
    }

    void Tick(uint32_t frames, uint32_t delta_ms) {
        for (uint32_t i = 0; i < frames; ++i) {
            Check(handle_, engine_tick(handle_, delta_ms), "engine_tick");
        }
    }

    fs::path game_root_;
    fs::path state_dir_;
    fs::path output_dir_;
    std::string startup_script_;
    bool repl_enabled_ = false;
    RuntimeSession session_;
    std::unique_ptr<KrkrDapServer> dap_server_;
    engine_handle_t handle_ = nullptr;
    uint64_t command_sequence_ = 0;
    uint64_t capture_sequence_ = 0;
};

void WriteJsonLine(const Json &value) {
    std::cout << value.dump() << '\n';
    std::cout.flush();
}

} // namespace

int main(int argc, char **argv) try {
    if (argc < 4) {
        std::cerr << "Usage: krkr-agent-host <game-root> <state-dir> "
                     "<capture-dir> [startup-script] [--enable-repl]\\n";
        return 2;
    }
    std::string startup_script;
    bool repl_enabled = false;
    std::optional<uint16_t> dap_port;
    for (int i = 4; i < argc; ++i) {
        const std::string argument = argv[i];
        if (argument == "--enable-repl") {
            repl_enabled = true;
        } else if (argument == "--dap-port") {
            if (++i >= argc) throw std::runtime_error("--dap-port needs a port number");
            const std::string value = argv[i];
            unsigned parsed_port = 0;
            const auto parsed = std::from_chars(value.data(), value.data() + value.size(), parsed_port);
            if (parsed.ec != std::errc{} || parsed.ptr != value.data() + value.size() || parsed_port > 65535) {
                throw std::runtime_error("--dap-port must be between 0 and 65535");
            }
            dap_port = static_cast<uint16_t>(parsed_port);
        } else if (startup_script.empty() && argument.rfind("--", 0) != 0) {
            startup_script = argument;
        } else {
            throw std::runtime_error("unknown or duplicate command-line argument: " + argument);
        }
    }
    ConfigureLoggingForStdioProtocol();
    aether::native_host::RegisterProviders();
    if (!aether::native_host::SupportsRuntime("kirikiri")) {
        throw std::runtime_error("KiriKiri native legacy services are unavailable");
    }

    AgentHost host(argv[1], argv[2], argv[3], startup_script, repl_enabled,
                   dap_port);
    WriteJsonLine(host.Ready());

    std::string line;
    bool quit = false;
    while (!quit && std::getline(std::cin, line)) {
        try {
            const Json request = Json::parse(line);
            WriteJsonLine(host.Handle(request, quit));
        } catch (const std::exception &error) {
            WriteJsonLine(Json{{"ok", false}, {"error", error.what()}});
        }
    }
    return 0;
} catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    return 1;
}
