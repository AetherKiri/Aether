#include "shiinario_runtime.h"

#include "embedded_data.h"
#include "engine_runtime_provider.h"
#include "freetype_fonts.h"
#include "openshiina.h"
#include "shiinario_probe.h"
#include "utf8_path.h"

#include <SDL.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace aether::shiinario {
namespace {

namespace fs = std::filesystem;

constexpr uint32_t kWmClose = 0x0010;
constexpr uint32_t kWmActivateApp = 0x001C;
constexpr uint32_t kWmKeyDown = 0x0100;
constexpr uint32_t kWmKeyUp = 0x0101;
constexpr uint32_t kWmSysKeyDown = 0x0104;
constexpr uint32_t kWmSysKeyUp = 0x0105;
constexpr uint32_t kWmMouseMove = 0x0200;
constexpr uint32_t kWmLButtonDown = 0x0201;
constexpr uint32_t kWmLButtonUp = 0x0202;
constexpr uint32_t kWmRButtonDown = 0x0204;
constexpr uint32_t kWmRButtonUp = 0x0205;
constexpr uint32_t kWmMButtonDown = 0x0207;
constexpr uint32_t kWmMButtonUp = 0x0208;
constexpr uint32_t kWmMouseWheel = 0x020A;

std::string QueryReport(os_engine *engine, const char *what) {
    if (!engine) return {};
    const int32_t len = os_report(engine, what, nullptr, 0);
    if (len <= 0) return {};
    std::string out(static_cast<size_t>(len), '\0');
    os_report(engine, what, out.data(), len + 1);
    return out;
}

intptr_t PackPoint(double x, double y) {
    const int16_t ix = static_cast<int16_t>(std::clamp(std::lround(x), -32768L, 32767L));
    const int16_t iy = static_cast<int16_t>(std::clamp(std::lround(y), -32768L, 32767L));
    return static_cast<intptr_t>(static_cast<uint16_t>(ix) | (static_cast<uint32_t>(static_cast<uint16_t>(iy)) << 16));
}

engine_result_t CopyText(const std::string &text, char *out, uint32_t size, uint32_t *written = nullptr) {
    if (written) *written = static_cast<uint32_t>(text.size());
    if (!out || size <= text.size()) return ENGINE_RESULT_INVALID_ARGUMENT;
    std::memcpy(out, text.c_str(), text.size() + 1);
    return ENGINE_RESULT_OK;
}

class Runtime {
public:
    Runtime(const engine_runtime_host_v1_t &host, const engine_create_desc_t *desc)
        : host_(host) {
        if (desc && desc->writable_path_utf8 && *desc->writable_path_utf8) {
            writable_dir_ = PathFromUtf8(desc->writable_path_utf8);
        }
        if (desc && desc->cache_path_utf8 && *desc->cache_path_utf8) {
            cache_dir_ = PathFromUtf8(desc->cache_path_utf8);
        }
    }

    ~Runtime() {
        CloseAudio();
        if (engine_) {
            os_destroy(engine_);
            engine_ = nullptr;
        }
    }

    void Log(uint32_t level, const char *message) const {
        if (host_.log && message) {
            host_.log(host_.user_data, level, "shiinario", message);
        }
    }

    void SetOption(std::string_view key, std::string_view value) {
        if (key == "default_font") {
            font_path_ = value;
            fonts_.SetFallbackFontPath(font_path_);
            if (engine_) os_set(engine_, "fonts_changed", "1");
        } else if (key == "shiinario.data_dir") {
            data_dir_override_ = value;
        } else if (key == "shiinario.save_dir") {
            save_dir_override_ = value;
        } else if (key == "shiinario.translation") {
            translation_override_ = value;
            has_translation_override_ = true;
            if (engine_ && !started_) os_set(engine_, "translation", translation_override_.c_str());
        } else if (key == "shiinario.code_page") {
            code_page_override_ = value;
            if (engine_ && !started_) {
                if (os_set(engine_, "code_page", code_page_override_.c_str())) {
                    const auto reported = QueryReport(engine_, "code_page");
                    if (!reported.empty()) fonts_.SetCodePage(std::atoi(reported.c_str()));
                }
            }
        } else if (key == "shiinario.test") {
            test_mode_ = (value == "1");
            if (engine_ && !started_) os_set(engine_, "test", test_mode_ ? "1" : "0");
        } else {
            throw std::invalid_argument("Unsupported ShiinaRio option");
        }
    }

    void Open(const char *raw_root, const char * /*startup_script*/) {
        CloseAudio();
        if (engine_) {
            os_destroy(engine_);
            engine_ = nullptr;
        }
        rgba_.clear();
        width_ = 0;
        height_ = 0;
        serial_ = 0;
        delivered_ = 0;
        elapsed_ms_ = 0;
        started_ = false;
        ended_ = false;
        paused_ = false;
        has_first_frame_ = false;

        std::error_code ec;
        root_ = PathFromUtf8(raw_root);
        if (fs::is_regular_file(root_, ec)) root_ = root_.parent_path();
        if (fs::exists(root_, ec)) {
            const auto canonical = fs::canonical(root_, ec);
            if (!ec) root_ = canonical;
        }
        if (root_.empty() || !fs::is_directory(root_, ec)) {
            throw std::runtime_error("ShiinaRio game directory does not exist: " + std::string(raw_root));
        }

        fs::path data_dir;
        if (!data_dir_override_.empty()) {
            data_dir = PathFromUtf8(data_dir_override_);
        } else {
            data_dir = MaterializeEmbeddedData(!cache_dir_.empty() ? cache_dir_ : writable_dir_);
        }

        fs::path saves_root;
        if (!save_dir_override_.empty()) {
            saves_root = PathFromUtf8(save_dir_override_);
        } else if (!writable_dir_.empty()) {
            saves_root = writable_dir_ / "shiinario";
        } else {
            saves_root = root_ / ".aether-saves" / "shiinario";
        }
        ec.clear();
        fs::create_directories(saves_root, ec);
        saves_root_ = PathToUtf8(saves_root);

        os_callbacks callbacks{};
        callbacks.size = static_cast<int32_t>(sizeof(callbacks));
        callbacks.user = this;
        callbacks.log = &Runtime::OnLog;
        callbacks.set_title = &Runtime::OnSetTitle;
        callbacks.set_full_screen = &Runtime::OnSetFullScreen;
        // Fonts user pointer must point to fonts_, so install a tiny adapter via static map? No —
        // os_callbacks shares a single `user` pointer across all callbacks, so route font callbacks
        // cleanly through `this` using a dedicated FreeTypeFonts trampoline table below!
        callbacks.font_create = &Runtime::OnFontCreate;
        callbacks.font_delete = &Runtime::OnFontDelete;
        callbacks.font_extent = &Runtime::OnFontExtent;
        callbacks.font_ascent = &Runtime::OnFontAscent;
        callbacks.font_glyph = &Runtime::OnFontGlyph;
        callbacks.font_add_memory = &Runtime::OnFontAddMemory;
        callbacks.font_gaiji = &Runtime::OnFontGaiji;
        callbacks.font_faces = &Runtime::OnFontFaces;

        fonts_.InstallCallbacks(font_trampoline_);
        if (!font_path_.empty()) {
            fonts_.SetFallbackFontPath(font_path_);
        }

        char err_buf[1024]{};
        const std::string data_utf8 = PathToUtf8(data_dir);
        const std::string root_utf8 = PathToUtf8(root_);
        engine_ = os_create(OS_VERSION, &callbacks, data_utf8.c_str(), root_utf8.c_str(),
                            saves_root_.c_str(), err_buf, static_cast<int32_t>(sizeof(err_buf)));
        if (!engine_) {
            throw std::runtime_error(err_buf[0] ? err_buf : "OpenShiina failed to start the game");
        }

        if (test_mode_) {
            os_set(engine_, "test", "1");
        }
        if (has_translation_override_) {
            os_set(engine_, "translation", translation_override_.c_str());
        }
        if (!code_page_override_.empty()) {
            os_set(engine_, "code_page", code_page_override_.c_str());
        }

        game_name_ = QueryReport(engine_, "game");
        engine_version_ = QueryReport(engine_, "engine");
        code_page_ = QueryReport(engine_, "code_page");
        if (!code_page_.empty()) {
            fonts_.SetCodePage(std::atoi(code_page_.c_str()));
        }

        if (!test_mode_) {
            OpenAudio();
        }
        // Run the initial frame so frame dimensions and pixels are ready right after open.
        Tick(0);
    }

    void Tick(uint32_t delta_ms) {
        if (!engine_ || paused_ || ended_) return;
        elapsed_ms_ += delta_ms;
        started_ = true;
        const int32_t rc = os_frame(engine_, elapsed_ms_);
        if (rc == OS_ERROR) {
            const std::string err = QueryReport(engine_, "error");
            throw std::runtime_error(err.empty() ? "ShiinaRio runtime error" : err);
        }
        CapturePicture();
        if (rc == OS_ENDED) {
            ended_ = true;
            if (host_.platform_request) {
                host_.platform_request(host_.user_data, "runtime_end", "");
            }
        }
    }

    void Pause(bool paused) {
        paused_ = paused;
        if (audio_device_) {
            SDL_PauseAudioDevice(audio_device_, paused ? 1 : 0);
        }
        if (engine_) {
            os_message(engine_, kWmActivateApp, paused ? 0 : 1, 0);
        }
    }

    void Input(const engine_input_event_t &event) {
        if (!engine_ || paused_ || ended_) return;
        const intptr_t point = PackPoint(event.x, event.y);
        switch (event.type) {
        case ENGINE_INPUT_EVENT_POINTER_MOVE:
            os_message(engine_, kWmMouseMove, 0, point);
            break;
        case ENGINE_INPUT_EVENT_POINTER_DOWN: {
            const uint32_t msg = event.button == 1 ? kWmRButtonDown
                               : event.button == 2 ? kWmMButtonDown
                                                   : kWmLButtonDown;
            os_message(engine_, msg, 0, point);
            break;
        }
        case ENGINE_INPUT_EVENT_POINTER_UP: {
            if (event.modifiers & ENGINE_INPUT_MODIFIER_POINTER_CANCEL) break;
            const uint32_t msg = event.button == 1 ? kWmRButtonUp
                               : event.button == 2 ? kWmMButtonUp
                                                   : kWmLButtonUp;
            os_message(engine_, msg, 0, point);
            break;
        }
        case ENGINE_INPUT_EVENT_POINTER_SCROLL: {
            const int16_t delta = static_cast<int16_t>(std::clamp(std::lround(event.delta_y * 120.0), -32768L, 32767L));
            const intptr_t wparam = static_cast<intptr_t>(static_cast<uint32_t>(static_cast<uint16_t>(delta)) << 16);
            os_message(engine_, kWmMouseWheel, wparam, point);
            break;
        }
        case ENGINE_INPUT_EVENT_KEY_DOWN: {
            const bool alt = (event.modifiers & 0x02) != 0;
            const intptr_t lparam = alt ? (1 << 29) : 0;
            os_message(engine_, alt ? kWmSysKeyDown : kWmKeyDown, static_cast<intptr_t>(event.key_code & 0xFF), lparam);
            break;
        }
        case ENGINE_INPUT_EVENT_KEY_UP: {
            const bool alt = (event.modifiers & 0x02) != 0;
            os_message(engine_, alt ? kWmSysKeyUp : kWmKeyUp, static_cast<intptr_t>(event.key_code & 0xFF), 0);
            break;
        }
        case ENGINE_INPUT_EVENT_BACK:
            os_message(engine_, kWmKeyDown, 0x1B, 0);
            os_message(engine_, kWmKeyUp, 0x1B, 0);
            break;
        default:
            break;
        }
    }

    std::string Info() const {
        return nlohmann::json{
            {"runtime", "shiinario"},
            {"game", game_name_},
            {"engine", engine_version_},
            {"code_page", code_page_},
            {"width", width_},
            {"height", height_},
            {"frames", serial_},
            {"ended", ended_},
            {"paused", paused_},
            {"saves", saves_root_},
            {"error", error},
        }.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
    }

    std::string error;
    std::vector<uint8_t> rgba_;
    uint32_t width_ = 0;
    uint32_t height_ = 0;
    uint64_t serial_ = 0;
    uint64_t delivered_ = 0;

private:
    void CapturePicture() {
        int32_t w = 0, h = 0, stride = 0;
        os_area changed{};
        const uint8_t *bgr = os_picture(engine_, &w, &h, &stride, &changed);
        if (!bgr || w <= 0 || h <= 0 || stride < w * 3) return;
        const bool dirty = !has_first_frame_ ||
                           static_cast<uint32_t>(w) != width_ ||
                           static_cast<uint32_t>(h) != height_ ||
                           (changed.right > changed.left && changed.bottom > changed.top);
        if (!dirty) return;
        width_ = static_cast<uint32_t>(w);
        height_ = static_cast<uint32_t>(h);
        rgba_.resize(static_cast<size_t>(width_) * static_cast<size_t>(height_) * 4);
        for (uint32_t y = 0; y < height_; ++y) {
            const uint8_t *src = bgr + static_cast<size_t>(y) * static_cast<size_t>(stride);
            uint8_t *dst = rgba_.data() + static_cast<size_t>(y) * static_cast<size_t>(width_) * 4;
            for (uint32_t x = 0; x < width_; ++x) {
                dst[x * 4 + 0] = src[x * 3 + 2];
                dst[x * 4 + 1] = src[x * 3 + 1];
                dst[x * 4 + 2] = src[x * 3 + 0];
                dst[x * 4 + 3] = 255;
            }
        }
        has_first_frame_ = true;
        ++serial_;
    }

    void OpenAudio() {
#if defined(__ANDROID__)
        // Godot owns the activity, so SDL_main never runs and SDLActivity's
        // Java audio bindings are unavailable. Use the native OpenSL ES driver.
        SDL_SetMainReady();
        SDL_SetHintWithPriority(SDL_HINT_AUDIODRIVER, "openslES", SDL_HINT_OVERRIDE);
#endif
        if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) {
            Log(ENGINE_RUNTIME_LOG_WARNING, SDL_GetError());
            return;
        }
        audio_initialized_ = true;
        SDL_AudioSpec spec{};
        spec.freq = 44100;
        spec.format = AUDIO_F32SYS;
        spec.channels = 2;
        spec.samples = 1024;
        spec.userdata = this;
        spec.callback = [](void *userdata, Uint8 *stream, int len) {
            auto *self = static_cast<Runtime *>(userdata);
            if (!self->engine_ || self->paused_ || len <= 0) {
                std::memset(stream, 0, static_cast<size_t>(std::max(len, 0)));
                return;
            }
            const int32_t frames = len / static_cast<int>(sizeof(float) * 2);
            os_mix(self->engine_, reinterpret_cast<float *>(stream), frames);
        };
        audio_device_ = SDL_OpenAudioDevice(nullptr, 0, &spec, nullptr, 0);
        if (audio_device_) {
            SDL_PauseAudioDevice(audio_device_, 0);
        } else {
            Log(ENGINE_RUNTIME_LOG_WARNING, SDL_GetError());
        }
    }

    void CloseAudio() {
        if (audio_device_) {
            SDL_CloseAudioDevice(audio_device_);
            audio_device_ = 0;
        }
        if (audio_initialized_) {
            SDL_QuitSubSystem(SDL_INIT_AUDIO);
            audio_initialized_ = false;
        }
    }

    static void OnLog(void *user, const char *line) {
        if (user && line) static_cast<Runtime *>(user)->Log(ENGINE_RUNTIME_LOG_INFO, line);
    }
    static void OnSetTitle(void *user, const char *title) {
        if (!user || !title) return;
        auto &self = *static_cast<Runtime *>(user);
        if (self.host_.platform_request) {
            self.host_.platform_request(self.host_.user_data, "runtime_title", title);
        }
    }
    static void OnSetFullScreen(void *user, int32_t full_screen) {
        if (!user) return;
        auto &self = *static_cast<Runtime *>(user);
        if (self.host_.platform_request) {
            self.host_.platform_request(self.host_.user_data, "runtime_window_mode",
                                        full_screen ? "fullscreen" : "windowed");
        }
    }
    static int32_t OnFontCreate(void *user, const os_font_request *req) {
        auto &self = *static_cast<Runtime *>(user);
        return self.font_trampoline_.font_create(&self.fonts_, req);
    }
    static void OnFontDelete(void *user, int32_t font) {
        auto &self = *static_cast<Runtime *>(user);
        self.font_trampoline_.font_delete(&self.fonts_, font);
    }
    static void OnFontExtent(void *user, int32_t font, const uint8_t *text, int32_t len, int32_t *w, int32_t *h) {
        auto &self = *static_cast<Runtime *>(user);
        self.font_trampoline_.font_extent(&self.fonts_, font, text, len, w, h);
    }
    static int32_t OnFontAscent(void *user, int32_t font) {
        auto &self = *static_cast<Runtime *>(user);
        return self.font_trampoline_.font_ascent(&self.fonts_, font);
    }
    static int32_t OnFontGlyph(void *user, int32_t font, int32_t code, os_glyph *glyph, uint8_t *bits, int32_t bits_size) {
        auto &self = *static_cast<Runtime *>(user);
        return self.font_trampoline_.font_glyph(&self.fonts_, font, code, glyph, bits, bits_size);
    }
    static int32_t OnFontAddMemory(void *user, const uint8_t *data, int32_t size) {
        auto &self = *static_cast<Runtime *>(user);
        return self.font_trampoline_.font_add_memory(&self.fonts_, data, size);
    }
    static void OnFontGaiji(void *user, int32_t count, const int32_t *codes, const char *const *texts) {
        auto &self = *static_cast<Runtime *>(user);
        self.font_trampoline_.font_gaiji(&self.fonts_, count, codes, texts);
    }
    static int32_t OnFontFaces(void *user, uint8_t *buffer, int32_t max_count) {
        auto &self = *static_cast<Runtime *>(user);
        return self.font_trampoline_.font_faces(&self.fonts_, buffer, max_count);
    }

    engine_runtime_host_v1_t host_{};
    fs::path writable_dir_;
    fs::path cache_dir_;
    fs::path root_;
    std::string saves_root_;
    std::string font_path_;
    std::string data_dir_override_;
    std::string save_dir_override_;
    std::string translation_override_;
    bool has_translation_override_ = false;
    std::string code_page_override_;
    bool test_mode_ = false;

    FreeTypeFonts fonts_;
    os_callbacks font_trampoline_{};
    os_engine *engine_ = nullptr;
    std::string game_name_;
    std::string engine_version_;
    std::string code_page_;
    uint32_t elapsed_ms_ = 0;
    bool started_ = false;
    bool ended_ = false;
    bool paused_ = false;
    bool has_first_frame_ = false;

    SDL_AudioDeviceID audio_device_ = 0;
    bool audio_initialized_ = false;
};

template <class F>
engine_result_t Call(void *p, F fn) {
    if (!p) return ENGINE_RESULT_INVALID_ARGUMENT;
    auto &runtime = *static_cast<Runtime *>(p);
    try {
        fn(runtime);
        return ENGINE_RESULT_OK;
    } catch (const std::invalid_argument &e) {
        runtime.error = e.what();
        return ENGINE_RESULT_INVALID_ARGUMENT;
    } catch (const std::exception &e) {
        runtime.error = e.what();
        return ENGINE_RESULT_IO_ERROR;
    } catch (...) {
        runtime.error = "Unknown ShiinaRio runtime error";
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
}

engine_runtime_provider_v1_t BuildProvider() {
    engine_runtime_provider_v1_t v{};
    v.struct_size = sizeof(v);
    v.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    v.runtime_id_utf8 = "shiinario";
    v.display_name_utf8 = "ShiinaRio / OpenShiina";
    v.priority = 90;
    v.probe = [](void *, const char *path) -> int32_t {
        return ProbeShiinaRioDirectory(path);
    };
    v.create = [](void *, const engine_runtime_host_v1_t *host, const engine_create_desc_t *desc, void **out) {
        if (!host || !out) return ENGINE_RESULT_INVALID_ARGUMENT;
        try {
            *out = new Runtime(*host, desc);
            return ENGINE_RESULT_OK;
        } catch (...) {
            return ENGINE_RESULT_INTERNAL_ERROR;
        }
    };
    v.destroy = [](void *p) { delete static_cast<Runtime *>(p); };
    v.open_game = [](void *p, const char *root, const char *entry) {
        if (!root || !*root) return ENGINE_RESULT_INVALID_ARGUMENT;
        return Call(p, [&](Runtime &r) { r.Open(root, entry); });
    };
    v.tick = [](void *p, uint32_t ms) {
        return Call(p, [&](Runtime &r) { r.Tick(ms); });
    };
    v.pause = [](void *p) {
        return Call(p, [](Runtime &r) { r.Pause(true); });
    };
    v.resume = [](void *p) {
        return Call(p, [](Runtime &r) { r.Pause(false); });
    };
    v.set_option = [](void *p, const engine_option_t *option) {
        if (!p || !option || !option->key_utf8 || !*option->key_utf8 || !option->value_utf8) {
            return ENGINE_RESULT_INVALID_ARGUMENT;
        }
        // The dispatcher skips unrelated options queued before provider selection
        // only when the provider reports NOT_SUPPORTED.
        const std::string_view key = option->key_utf8;
        if (key != "default_font" && !key.starts_with("shiinario.")) {
            return ENGINE_RESULT_NOT_SUPPORTED;
        }
        return Call(p, [&](Runtime &r) { r.SetOption(key, option->value_utf8); });
    };
    v.set_surface_size = [](void *p, uint32_t w, uint32_t h) {
        return (p && w && h) ? ENGINE_RESULT_OK : ENGINE_RESULT_INVALID_ARGUMENT;
    };
    v.send_input = [](void *p, const engine_input_event_t *e) {
        if (!e || e->struct_size < sizeof(*e) || !std::isfinite(e->x) || !std::isfinite(e->y)) {
            return ENGINE_RESULT_INVALID_ARGUMENT;
        }
        return Call(p, [&](Runtime &r) { r.Input(*e); });
    };
    v.get_frame_desc = [](void *p, engine_frame_desc_t *out) {
        if (!p || !out || out->struct_size < sizeof(*out)) return ENGINE_RESULT_INVALID_ARGUMENT;
        auto &r = *static_cast<Runtime *>(p);
        if (!r.serial_) return ENGINE_RESULT_INVALID_STATE;
        out->width = r.width_;
        out->height = r.height_;
        out->stride_bytes = r.width_ * 4;
        out->frame_serial = r.serial_;
        out->pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
        return ENGINE_RESULT_OK;
    };
    v.read_frame_rgba = [](void *p, void *out, size_t size) {
        if (!p || !out) return ENGINE_RESULT_INVALID_ARGUMENT;
        auto &r = *static_cast<Runtime *>(p);
        if (!r.serial_ || size < r.rgba_.size()) return ENGINE_RESULT_INVALID_ARGUMENT;
        std::memcpy(out, r.rgba_.data(), r.rgba_.size());
        r.delivered_ = r.serial_;
        return ENGINE_RESULT_OK;
    };
    v.get_frame_rendered_flag = [](void *p, uint32_t *out) {
        if (!p || !out) return ENGINE_RESULT_INVALID_ARGUMENT;
        auto &r = *static_cast<Runtime *>(p);
        *out = r.serial_ != r.delivered_ ? 1u : 0u;
        return ENGINE_RESULT_OK;
    };
    v.get_renderer_info = [](void *, char *out, uint32_t size) {
        return CopyText("backend=shiinario native-software frame=rgba", out, size);
    };
    v.get_plugin_debug_info = [](void *p, char *out, uint32_t size, uint32_t *written) {
        if (!p) return ENGINE_RESULT_INVALID_ARGUMENT;
        return CopyText(static_cast<Runtime *>(p)->Info(), out, size, written);
    };
    v.get_last_error = [](void *p) -> const char * {
        return p ? static_cast<Runtime *>(p)->error.c_str() : "No ShiinaRio session";
    };
    return v;
}

} // namespace

void RegisterProvider() {
    static const auto provider = BuildProvider();
    engine_register_runtime_provider(&provider);
}

} // namespace aether::shiinario
