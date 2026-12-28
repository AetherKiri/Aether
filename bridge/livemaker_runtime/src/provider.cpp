#include "livemaker_runtime.h"
#include "aether_livemaker.h"
#include "aether/game_detection.h"
#include "engine_runtime_provider.h"

#include <SDL.h>
#if defined(__ANDROID__)
#include <openssl/sha.h>
#endif
#include <cstring>
#include <filesystem>
#include <memory>
#include <mutex>
#include <string>
#if defined(_WIN32)
#define NOMINMAX
#include <windows.h>
#else
#include <dlfcn.h>
#endif

namespace aether::livemaker {
void *MediaSymbol(const char *name);
namespace {
namespace fs = std::filesystem;

// NativeAOT owns process-wide state. Keep the image loaded between sessions.
struct Host {
    lm_api api{};
    std::string error;

    Host() {
        using GetApi = decltype(&aether_livemaker_get_api);
#if defined(_WIN32)
        HMODULE module = nullptr;
        wchar_t path[32768]{};
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                reinterpret_cast<LPCWSTR>(&RegisterProvider), &module) || !GetModuleFileNameW(module, path, 32768)) {
            error = "Cannot locate LiveMaker provider";
            return;
        }
        auto library = fs::path(path).parent_path() / "aether_livemaker.dll";
        auto image = LoadLibraryExW(library.c_str(), nullptr,
            LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
        auto get_api = image ? reinterpret_cast<GetApi>(GetProcAddress(image, "aether_livemaker_get_api")) : nullptr;
#else
#if defined(__ANDROID__)
        const fs::path library = "libaether_livemaker.so";
#else
        Dl_info info{};
        if (!dladdr(reinterpret_cast<const void *>(&RegisterProvider), &info) || !info.dli_fname) {
            error = "Cannot locate LiveMaker provider";
            return;
        }
        auto directory = fs::path(info.dli_fname).parent_path();
#if defined(AETHER_LIVEMAKER_IOS)
        const auto library = directory / "Frameworks/AetherLiveMaker.framework/AetherLiveMaker";
#elif defined(__APPLE__)
        const auto library = directory / "aether_livemaker.dylib";
#else
        const auto library = directory / "libaether_livemaker.so";
#endif
#endif
        void *image = dlopen(library.c_str(), RTLD_NOW | RTLD_LOCAL);
        auto get_api = image ? reinterpret_cast<GetApi>(dlsym(image, "aether_livemaker_get_api")) : nullptr;
        if (!get_api) {
            const auto *detail = dlerror();
            error = detail ? detail : "Cannot load LiveMaker host";
            return;
        }
#endif
        if (!get_api || !get_api(&api, sizeof(api)))
            error = "LiveMaker NativeAOT host is absent or incompatible";
    }
};

struct Runtime {
    engine_runtime_host_v1_t host{};
    lm_api api{};
    lm_frame frame{};
    void *game = nullptr;
    std::string writable, error;
    uint64_t delivered = 0;
    SDL_AudioDeviceID device = 0;
    bool audio_initialized = false;
    bool paused = false;

    ~Runtime() {
        CloseAudio();
        if (game) api.close(game);
    }

    void CloseAudio() {
        if (device) SDL_CloseAudioDevice(device);
        if (audio_initialized) SDL_QuitSubSystem(SDL_INIT_AUDIO);
        device = 0;
        audio_initialized = false;
    }

    static void Log(void *context, int32_t level, const char *message) {
        auto *self = static_cast<Runtime *>(context);
        if (level == ENGINE_RUNTIME_LOG_ERROR) self->error = message;
        if (self->host.log) self->host.log(self->host.user_data, level, "livemaker", message);
    }

    void OpenAudio() {
        // The frontend owns main, so SDL's mobile bootstrap never runs.
        SDL_SetMainReady();
#ifdef __ANDROID__
        SDL_SetHintWithPriority(SDL_HINT_AUDIODRIVER, "openslES", SDL_HINT_OVERRIDE);
#endif
        audio_initialized = SDL_InitSubSystem(SDL_INIT_AUDIO) == 0;
        if (audio_initialized) {
            SDL_AudioSpec spec{};
            spec.freq = 48000;
            spec.format = AUDIO_F32SYS;
            spec.channels = 2;
            spec.samples = 1024;
            spec.userdata = this;
            spec.callback = [](void *context, Uint8 *stream, int size) {
                auto *self = static_cast<Runtime *>(context);
                self->api.mix(self->game, reinterpret_cast<float *>(stream), size / sizeof(float));
            };
            device = SDL_OpenAudioDevice(nullptr, 0, &spec, nullptr, 0);
        }
        // A silent device must not stall movie waits. The VM consumes the
        // same number of samples from its tick clock when no device opens.
        if (!device) Log(this, ENGINE_RUNTIME_LOG_WARNING, SDL_GetError());
    }
};

int32_t Probe(void *, const char *root) {
    return root && *root && game_detection::IsLiveMakerDirectory(game_detection::DiskFiles(), root) ? 95 : 0;
}

engine_result_t Create(void *, const engine_runtime_host_v1_t *host, const engine_create_desc_t *desc, void **output) {
    if (!output || !host || !desc || host->struct_size < sizeof(*host) || desc->struct_size < sizeof(*desc))
        return ENGINE_RESULT_INVALID_ARGUMENT;
    *output = nullptr;
    if (host->api_version != ENGINE_RUNTIME_PROVIDER_API_VERSION) return ENGINE_RESULT_NOT_SUPPORTED;
    try {
        auto runtime = std::make_unique<Runtime>();
        runtime->host = *host;
        if (desc->writable_path_utf8) runtime->writable = desc->writable_path_utf8;
        *output = runtime.release();
        return ENGINE_RESULT_OK;
    } catch (const std::exception &) { return ENGINE_RESULT_INTERNAL_ERROR; }
}

engine_result_t Open(void *opaque, const char *root, const char *startup) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (runtime.game) return ENGINE_RESULT_INVALID_STATE;
    if (runtime.writable.empty() || !root || !*root) {
        runtime.error = "LiveMaker requires a game directory and an isolated writable directory";
        return ENGINE_RESULT_INVALID_ARGUMENT;
    }
    if ((startup && *startup) || !Probe(nullptr, root)) {
        runtime.error = "Select a LiveMaker game directory. The project defines its startup script.";
        return ENGINE_RESULT_NOT_SUPPORTED;
    }
    static const Host host;
    if (!host.error.empty()) {
        runtime.error = host.error;
        return ENGINE_RESULT_IO_ERROR;
    }
    runtime.api = host.api;
    runtime.error.clear();
    runtime.OpenAudio();
    lm_host callbacks{&runtime, Runtime::Log, MediaSymbol, nullptr};
#ifdef __ANDROID__
    // NativeAOT's linux-bionic crypto shim expects desktop OpenSSL symbols.
    // Use the same SHA-256 implementation Aether links from vcpkg.
    callbacks.sha256 = [](const uint8_t *data, uintptr_t size, uint8_t *digest) -> int32_t {
        return SHA256(data, size, digest) != nullptr;
    };
#endif
    runtime.game = runtime.api.open(&callbacks, root, runtime.writable.c_str(), !runtime.device, &runtime.frame);
    if (!runtime.game) {
        runtime.CloseAudio();
        return ENGINE_RESULT_IO_ERROR;
    }
    if (runtime.device) SDL_PauseAudioDevice(runtime.device, 0);
    return ENGINE_RESULT_OK;
}

engine_result_t Tick(void *opaque, uint32_t delta_ms) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (!runtime.game) return ENGINE_RESULT_INVALID_STATE;
    if (runtime.paused) return ENGINE_RESULT_OK;
    int status = runtime.api.tick(runtime.game, delta_ms, &runtime.frame);
    if (status > 0) {
        runtime.error = "LiveMaker runtime requested termination";
        return ENGINE_RESULT_INVALID_STATE;
    }
    return status == 0 ? ENGINE_RESULT_OK : ENGINE_RESULT_INTERNAL_ERROR;
}

engine_result_t Pause(void *opaque, bool paused) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (!runtime.game) return ENGINE_RESULT_INVALID_STATE;
    if (runtime.device) SDL_PauseAudioDevice(runtime.device, paused);
    runtime.paused = paused;
    if (paused && runtime.api.event(runtime.game, LM_SUSPEND, 0, 0, 0, 0) != 0) return ENGINE_RESULT_INTERNAL_ERROR;
    return ENGINE_RESULT_OK;
}

engine_result_t FrameDesc(void *opaque, engine_frame_desc_t *desc) {
    const auto &runtime = *static_cast<Runtime *>(opaque);
    if (!desc || desc->struct_size < sizeof(*desc)) return ENGINE_RESULT_INVALID_ARGUMENT;
    if (!runtime.game) return ENGINE_RESULT_INVALID_STATE;
    const auto size = desc->struct_size;
    *desc = {};
    desc->struct_size = size;
    desc->width = runtime.frame.width;
    desc->height = runtime.frame.height;
    desc->stride_bytes = desc->width * 4;
    desc->pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
    desc->frame_serial = runtime.frame.serial;
    return ENGINE_RESULT_OK;
}

engine_result_t Read(void *opaque, void *pixels, size_t size) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (!runtime.game) return ENGINE_RESULT_INVALID_STATE;
    if (!pixels || size < size_t(runtime.frame.width) * runtime.frame.height * 4) return ENGINE_RESULT_INVALID_ARGUMENT;
    if (runtime.api.read(runtime.game, static_cast<uint8_t *>(pixels), size) != 0) return ENGINE_RESULT_INTERNAL_ERROR;
    runtime.delivered = runtime.frame.serial;
    return ENGINE_RESULT_OK;
}

engine_result_t Input(void *opaque, const engine_input_event_t *event) {
    auto &runtime = *static_cast<Runtime *>(opaque);
    if (!runtime.game) return ENGINE_RESULT_INVALID_STATE;
    if (!event || event->struct_size < sizeof(*event)) return ENGINE_RESULT_INVALID_ARGUMENT;
    if (runtime.paused) return ENGINE_RESULT_OK;
    auto send = [&](lm_event type, int value = 0, float wheel = 0) {
        return runtime.api.event(runtime.game, type, value, float(event->x), float(event->y), wheel) == 0
            ? ENGINE_RESULT_OK : ENGINE_RESULT_INTERNAL_ERROR;
    };
    switch (event->type) {
        case ENGINE_INPUT_EVENT_POINTER_MOVE: return send(LM_MOVE);
        case ENGINE_INPUT_EVENT_POINTER_DOWN:
        case ENGINE_INPUT_EVENT_POINTER_UP:
            if (event->button < 0 || event->button > 1) return ENGINE_RESULT_NOT_SUPPORTED;
            return send(event->type == ENGINE_INPUT_EVENT_POINTER_DOWN ? LM_DOWN : LM_UP, event->button);
        case ENGINE_INPUT_EVENT_POINTER_SCROLL: return send(LM_SCROLL, 0, float(event->delta_y));
        case ENGINE_INPUT_EVENT_KEY_DOWN: return send(LM_KEYDOWN, event->key_code);
        case ENGINE_INPUT_EVENT_KEY_UP: return send(LM_KEYUP, event->key_code);
        case ENGINE_INPUT_EVENT_TEXT_INPUT: return send(LM_TEXT, int(event->unicode_codepoint));
        case ENGINE_INPUT_EVENT_BACK:
            if (send(LM_KEYDOWN, 27) != ENGINE_RESULT_OK) return ENGINE_RESULT_INTERNAL_ERROR;
            return send(LM_KEYUP, 27);
        default: return ENGINE_RESULT_NOT_SUPPORTED;
    }
}

engine_result_t EditDetails(void *opaque, engine_text_input_state_t *state) {
    if (!state || state->struct_size < sizeof(*state)) return ENGINE_RESULT_INVALID_ARGUMENT;
    auto &runtime = *static_cast<Runtime *>(opaque);
    *state = {};
    state->struct_size = sizeof(*state);
    if (!runtime.game || runtime.paused) return ENGINE_RESULT_OK;
    lm_edit edit{};
    int active = runtime.api.edit(runtime.game, &edit, nullptr, 0);
    if (active < 0) return ENGINE_RESULT_INTERNAL_ERROR;
    if (active) {
        state->ime_active = 1;
        state->attention_point_valid = 1;
        state->attention_x = edit.x;
        state->attention_y = edit.y;
        state->text_available = 1;
        state->text_utf8_bytes = edit.length;
        state->selection_start = edit.start;
        state->selection_end = edit.end;
    }
    return ENGINE_RESULT_OK;
}

engine_result_t CopyEdit(void *opaque, char *out, uint32_t size, uint32_t *written) {
    if (!out || !size || !written) return ENGINE_RESULT_INVALID_ARGUMENT;
    auto &runtime = *static_cast<Runtime *>(opaque);
    *written = 0;
    out[0] = 0;
    if (!runtime.game || runtime.paused) return ENGINE_RESULT_OK;
    lm_edit edit{};
    int status = runtime.api.edit(runtime.game, &edit, reinterpret_cast<uint8_t *>(out), size);
    if (status < 0) return edit.length >= size ? ENGINE_RESULT_INVALID_ARGUMENT : ENGINE_RESULT_INTERNAL_ERROR;
    *written = edit.length;
    return ENGINE_RESULT_OK;
}

engine_runtime_provider_v1_t Provider() {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = "livemaker";
    provider.display_name_utf8 = "LiveMaker 3";
    provider.priority = 95;
    provider.probe = Probe;
    provider.create = Create;
    provider.destroy = [](void *opaque) { delete static_cast<Runtime *>(opaque); };
    provider.open_game = Open;
    provider.tick = Tick;
    provider.pause = [](void *opaque) { return Pause(opaque, true); };
    provider.resume = [](void *opaque) { return Pause(opaque, false); };
    provider.set_option = [](void *, const engine_option_t *) { return ENGINE_RESULT_NOT_SUPPORTED; };
    provider.set_surface_size = [](void *, uint32_t width, uint32_t height) {
        // The VM always uses project coordinates. The frontend scales the RGBA frame.
        return width && height ? ENGINE_RESULT_OK : ENGINE_RESULT_INVALID_ARGUMENT;
    };
    provider.get_frame_desc = FrameDesc;
    provider.read_frame_rgba = Read;
    provider.send_input = Input;
    provider.get_text_input_details = EditDetails;
    provider.copy_text_input_text = CopyEdit;
    provider.get_frame_rendered_flag = [](void *opaque, uint32_t *out) {
        const auto &runtime = *static_cast<Runtime *>(opaque);
        if (!out) return ENGINE_RESULT_INVALID_ARGUMENT;
        *out = runtime.frame.serial != runtime.delivered;
        return ENGINE_RESULT_OK;
    };
    provider.get_renderer_info = [](void *, char *out, uint32_t size) {
        constexpr char info[] = "backend=livemaker runtime=livemaker host=NativeAOT render=RGBA8888";
        if (!out || size < sizeof(info)) return ENGINE_RESULT_INVALID_ARGUMENT;
        std::memcpy(out, info, sizeof(info));
        return ENGINE_RESULT_OK;
    };
    provider.get_last_error = [](void *opaque) { return static_cast<Runtime *>(opaque)->error.c_str(); };
    return provider;
}
} // namespace

void RegisterProvider() {
    static const auto provider = Provider();
    static std::once_flag once;
    std::call_once(once, [] { engine_register_runtime_provider(&provider); });
}
} // namespace aether::livemaker
