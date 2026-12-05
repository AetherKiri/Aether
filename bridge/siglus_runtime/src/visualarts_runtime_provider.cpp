#include "visualarts_runtime.h"

#include "engine_runtime_provider.h"
#include "siglus_audio_output.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <new>
#include <string>

extern "C" {
struct VisualArtsSession;
uint32_t aether_visualarts_probe(const char *root);
VisualArtsSession *aether_visualarts_open(const char *root, const char *engine,
    const char *font, char *error, size_t error_size);
void aether_visualarts_close(VisualArtsSession *session);
int32_t aether_visualarts_step(VisualArtsSession *session, uint32_t dt_ms);
const char *aether_visualarts_error(const VisualArtsSession *session);
const uint8_t *aether_visualarts_frame(const VisualArtsSession *session,
    uint32_t *width, uint32_t *height, size_t *length);
void aether_visualarts_pause(VisualArtsSession *session, bool paused);
void aether_visualarts_move(VisualArtsSession *session, int32_t x, int32_t y);
void aether_visualarts_button(VisualArtsSession *session, bool right, bool pressed, bool cancelled);
void aether_visualarts_wheel(VisualArtsSession *session, bool up);
void aether_visualarts_key(VisualArtsSession *session, uint32_t vk, bool pressed);
void aether_visualarts_text(VisualArtsSession *session, uint32_t codepoint);
bool aether_visualarts_cursor_visible(const VisualArtsSession *session);
bool aether_visualarts_text_input_active(const VisualArtsSession *session);
}

namespace aetherkiri::visualarts {
namespace {

struct EngineInfo {
    Engine kind;
    const char *id;
    const char *name;
};

std::array<EngineInfo, 3> engines{{
    {Engine::Avg32, "avg32", "AVG32"},
    {Engine::RealLive, "reallive", "RealLive"},
    {Engine::Uk2, "uk2", "UK2"},
}};

struct Runtime {
    const EngineInfo &engine;
    const engine_runtime_host_v1_t host;
    VisualArtsSession *session = nullptr;
    std::string font;
    std::string error;
    uint64_t serial = 0;
    uint64_t delivered = 0;
    bool paused = false;
    bool cursor_visible = true;

    Runtime(const EngineInfo &engine, const engine_runtime_host_v1_t &host)
        : engine(engine), host(host) {}

    void Close() {
        if (session != nullptr) {
            siglus::audio::StopOutput();
            aether_visualarts_close(session);
            session = nullptr;
        }
    }
};

int32_t ProbeProvider(void *context, const char *root) {
    return Probe(root) == static_cast<const EngineInfo *>(context)->kind ? 95 : 0;
}

engine_result_t Create(void *context, const engine_runtime_host_v1_t *host,
                       const engine_create_desc_t *, void **out_runtime) {
    if (context == nullptr || host == nullptr || out_runtime == nullptr) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    *out_runtime = nullptr;
    if (host->api_version != ENGINE_RUNTIME_PROVIDER_API_VERSION) {
        return ENGINE_RESULT_NOT_SUPPORTED;
    }
    *out_runtime = new (std::nothrow) Runtime{*static_cast<const EngineInfo *>(context), *host};
    return *out_runtime != nullptr ? ENGINE_RESULT_OK : ENGINE_RESULT_INTERNAL_ERROR;
}

void Destroy(void *opaque) {
    auto *runtime = static_cast<Runtime *>(opaque);
    runtime->Close();
    delete runtime;
}

engine_result_t Open(void *opaque, const char *root, const char *) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    runtime.Close();
    runtime.error.clear();
    runtime.serial = 0;
    runtime.delivered = 0;
    runtime.paused = false;
    runtime.cursor_visible = true;
    char detail[1024]{};
    runtime.session = aether_visualarts_open(root, runtime.engine.id,
        runtime.font.c_str(), detail, sizeof(detail));
    if (runtime.session == nullptr) {
        runtime.error = detail;
        return ENGINE_RESULT_IO_ERROR;
    }

    std::string audio_error;
    if (!siglus::audio::StartOutput(audio_error) && runtime.host.log != nullptr) {
        runtime.host.log(runtime.host.user_data, ENGINE_RUNTIME_LOG_WARNING,
                         runtime.engine.id, audio_error.c_str());
    }
    return ENGINE_RESULT_OK;
}

engine_result_t Tick(void *opaque, uint32_t delta_ms) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (runtime.session == nullptr) {
        return ENGINE_RESULT_INVALID_STATE;
    }
    if (runtime.paused) {
        return ENGINE_RESULT_OK;
    }
    const int32_t status = aether_visualarts_step(runtime.session, delta_ms);
    if (status != 0) {
        runtime.error = status > 0 ? "runtime requested termination" : aether_visualarts_error(runtime.session);
        runtime.Close();
        return status > 0 ? ENGINE_RESULT_INVALID_STATE : ENGINE_RESULT_INTERNAL_ERROR;
    }
    ++runtime.serial;
    const bool visible = aether_visualarts_cursor_visible(runtime.session);
    if (runtime.cursor_visible != visible && runtime.host.platform_request != nullptr) {
        runtime.host.platform_request(runtime.host.user_data, "runtime_cursor_visible",
                                      visible ? "visible=1" : "visible=0");
    }
    runtime.cursor_visible = visible;
    return ENGINE_RESULT_OK;
}

engine_result_t SetPaused(void *opaque, bool paused) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (runtime.session == nullptr) {
        return ENGINE_RESULT_INVALID_STATE;
    }
    aether_visualarts_pause(runtime.session, paused);
    siglus::audio::SetPaused(paused);
    runtime.paused = paused;
    return ENGINE_RESULT_OK;
}

engine_result_t SetOption(void *opaque, const engine_option_t *option) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (option == nullptr || option->key_utf8 == nullptr || option->value_utf8 == nullptr) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    if (std::strcmp(option->key_utf8, "default_font") == 0) {
        runtime.font = option->value_utf8;
        return ENGINE_RESULT_OK;
    }
    return ENGINE_RESULT_NOT_SUPPORTED;
}

engine_result_t GetFrameDesc(void *opaque, engine_frame_desc_t *desc) {
    const auto &runtime = *static_cast<const Runtime *>(opaque);
    if (desc == nullptr || desc->struct_size < sizeof(engine_frame_desc_t)) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    if (runtime.session == nullptr) {
        return ENGINE_RESULT_INVALID_STATE;
    }
    size_t length = 0;
    *desc = {};
    desc->struct_size = sizeof(*desc);
    aether_visualarts_frame(runtime.session, &desc->width, &desc->height, &length);
    desc->stride_bytes = desc->width * 4;
    desc->pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
    desc->frame_serial = runtime.serial;
    return ENGINE_RESULT_OK;
}

engine_result_t ReadFrame(void *opaque, void *pixels, size_t size) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (runtime.session == nullptr) {
        return ENGINE_RESULT_INVALID_STATE;
    }
    uint32_t width = 0, height = 0;
    size_t length = 0;
    const auto *frame = aether_visualarts_frame(runtime.session, &width, &height, &length);
    if (pixels == nullptr || length != static_cast<uint64_t>(width) * height * 4 || size < length) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    std::memcpy(pixels, frame, length);
    runtime.delivered = runtime.serial;
    return ENGINE_RESULT_OK;
}

engine_result_t GetFrameRendered(void *opaque, uint32_t *rendered) {
    const auto &runtime = *static_cast<const Runtime *>(opaque);
    if (rendered == nullptr) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    *rendered = runtime.session != nullptr && runtime.serial != runtime.delivered;
    return ENGINE_RESULT_OK;
}

engine_result_t SendInput(void *opaque, const engine_input_event_t *event) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (event == nullptr || event->struct_size < sizeof(engine_input_event_t)) {
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    auto *session = runtime.session;
    if (session == nullptr || runtime.paused) {
        return ENGINE_RESULT_INVALID_STATE;
    }
    const auto move = [&] {
        if (std::isfinite(event->x) && std::isfinite(event->y)) {
            const auto coordinate = [](double value) {
                return static_cast<int32_t>(std::clamp(value, double(INT32_MIN), double(INT32_MAX)));
            };
            aether_visualarts_move(session, coordinate(event->x), coordinate(event->y));
        }
    };
    switch (event->type) {
        case ENGINE_INPUT_EVENT_POINTER_DOWN:
        case ENGINE_INPUT_EVENT_POINTER_UP:
            if (event->button == 0 || event->button == 1) {
                move();
                aether_visualarts_button(session, event->button == 1,
                    event->type == ENGINE_INPUT_EVENT_POINTER_DOWN,
                    (event->modifiers & ENGINE_INPUT_MODIFIER_POINTER_CANCEL) != 0);
            }
            break;
        case ENGINE_INPUT_EVENT_POINTER_MOVE:
            move();
            break;
        case ENGINE_INPUT_EVENT_POINTER_SCROLL:
            if (event->delta_y != 0) {
                aether_visualarts_wheel(session, event->delta_y > 0);
            }
            break;
        case ENGINE_INPUT_EVENT_KEY_DOWN:
        case ENGINE_INPUT_EVENT_KEY_UP:
            aether_visualarts_key(session, event->key_code, event->type == ENGINE_INPUT_EVENT_KEY_DOWN);
            break;
        case ENGINE_INPUT_EVENT_TEXT_INPUT:
            aether_visualarts_text(session, event->unicode_codepoint);
            break;
        case ENGINE_INPUT_EVENT_BACK:
            aether_visualarts_key(session, 0x1b, true);
            aether_visualarts_key(session, 0x1b, false);
            break;
        default:
            return ENGINE_RESULT_NOT_SUPPORTED;
    }
    return ENGINE_RESULT_OK;
}

} // namespace

Engine Probe(const char *root) {
    return root != nullptr && *root ? static_cast<Engine>(aether_visualarts_probe(root)) : Engine::Unknown;
}

void RegisterRuntimeProviders() {
    static const auto providers = [] {
        std::array<engine_runtime_provider_v1_t, engines.size()> result{};
        for (size_t index = 0; index < result.size(); ++index) {
            auto &engine = engines[index];
            auto &provider = result[index];
            provider.struct_size = sizeof(provider);
            provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
            provider.runtime_id_utf8 = engine.id;
            provider.display_name_utf8 = engine.name;
            provider.priority = 90;
            provider.provider_user_data = &engine;
            provider.probe = ProbeProvider;
            provider.create = Create;
            provider.destroy = Destroy;
            provider.open_game = Open;
            provider.tick = Tick;
            provider.pause = [](void *opaque) { return SetPaused(opaque, true); };
            provider.resume = [](void *opaque) { return SetPaused(opaque, false); };
            provider.set_option = SetOption;
            provider.set_surface_size = [](void *opaque, uint32_t width, uint32_t height) {
                // The host scales the frame from the game's native resolution.
                return opaque != nullptr && width != 0 && height != 0
                    ? ENGINE_RESULT_OK : ENGINE_RESULT_INVALID_ARGUMENT;
            };
            provider.get_frame_desc = GetFrameDesc;
            provider.read_frame_rgba = ReadFrame;
            provider.get_frame_rendered_flag = GetFrameRendered;
            provider.send_input = SendInput;
            provider.get_text_input_state = [](void *opaque, uint32_t *flags) {
                if (flags == nullptr) {
                    return ENGINE_RESULT_INVALID_ARGUMENT;
                }
                const auto *session = static_cast<const Runtime *>(opaque)->session;
                *flags = session != nullptr && aether_visualarts_text_input_active(session)
                    ? ENGINE_TEXT_INPUT_STATE_ACTIVE : ENGINE_TEXT_INPUT_STATE_NONE;
                return ENGINE_RESULT_OK;
            };
            provider.get_last_error = [](void *opaque) { return static_cast<const Runtime *>(opaque)->error.c_str(); };
        }
        return result;
    }();
    for (const auto &provider : providers) {
        engine_register_runtime_provider(&provider);
    }
}

} // namespace aetherkiri::visualarts
