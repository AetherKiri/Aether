#include "majiro_provider.h"
#include "media.h"
#include "font_archive.h"
#include <charconv>
#include <array>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

extern "C" {
struct MajiroGame;
void *majiro_cell_open(const uint8_t *, size_t, uint32_t, int, int, bool, bool, void *);
int majiro_cell_render(void *, uint32_t, int, uint8_t *, size_t);
void majiro_cell_close(void *);
void mj_install_cells(decltype(&majiro_cell_open), decltype(&majiro_cell_render), decltype(&majiro_cell_close));
bool mj_probe(const char *);
MajiroGame *mj_open(const char *, const char *, const char *, const char *,
                    const char *, MajiroFontArchive, char *, size_t);
bool mj_close(MajiroGame *, char *, size_t);
bool mj_tick(MajiroGame *, char *, size_t);
void mj_frame(const MajiroGame *, uint32_t *, uint32_t *, uint64_t *);
void mj_set_client_size(MajiroGame *, uint32_t, uint32_t);
bool mj_read(const MajiroGame *, uint8_t *, size_t, char *, size_t);
bool mj_input(MajiroGame *, uint32_t, int32_t, int32_t, int32_t, char *,
              size_t);
bool mj_pause(MajiroGame *, bool, char *, size_t);
size_t mj_take_request(MajiroGame *, char *, size_t, char *, size_t);
bool mj_window_command(MajiroGame *, uint32_t, char *, size_t);
bool mj_answer_form(MajiroGame *, const char *, char *, size_t);
bool mj_answer_message(MajiroGame *, bool, char *, size_t);
bool mj_answer_export(MajiroGame *, const char *, char *, size_t);
bool mj_answer_dialog(MajiroGame *, const char *, char *, size_t);
size_t mj_debug(const MajiroGame *, char *, size_t);
}

namespace {
    struct Instance {
        engine_runtime_host_v1_t host{};
        std::string bank, font, encoding;
#if defined(AETHER_MAJIRO_ANDROID)
        std::string fallback_font;
#endif
        std::array<char, 1024> error{};
        MajiroGame *game = nullptr;
        uint64_t last_frame = UINT64_MAX;
        bool rendered = false;
        uint32_t client_width = 0, client_height = 0;
        ~Instance() {
            if(game)
                checked(mj_close(game, error.data(), error.size()));
        }
        engine_result_t checked(bool ok) {
            if(ok)
                return ENGINE_RESULT_OK;
            if(host.log)
                host.log(host.user_data, ENGINE_RUNTIME_LOG_ERROR, "majiro",
                         error.data());
            return ENGINE_RESULT_INVALID_STATE;
        }
    };
    template <class Work>
    engine_result_t run(void *opaque, Work work) {
        auto *i = static_cast<Instance *>(opaque);
        return i && i->game ? i->checked(work(*i))
                            : ENGINE_RESULT_INVALID_STATE;
    }
    int vk(int key) {
        if(key > 0 && key <= 255)
            return key;
        switch(key) {
            case 4194305:
                return 27;
            case 4194306:
                return 9;
            case 4194308:
                return 8;
            case 4194309:
            case 4194310:
                return 13;
            case 4194311:
                return 45;
            case 4194312:
                return 46;
            case 4194313:
                return 19;
            case 4194317:
                return 36;
            case 4194318:
                return 35;
            case 4194319:
                return 37;
            case 4194320:
                return 38;
            case 4194321:
                return 39;
            case 4194322:
                return 40;
            case 4194323:
                return 33;
            case 4194324:
                return 34;
            case 4194325:
                return 16;
            case 4194326:
                return 17;
            case 4194328:
                return 18;
            default:
                return key >= 4194332 && key <= 4194355 ? 112 + (key - 4194332)
                                                        : 0;
        }
    }
    engine_runtime_provider_v1_t descriptor() {
        engine_runtime_provider_v1_t p{};
        p.struct_size = sizeof(p);
        p.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
        p.runtime_id_utf8 = "majiro";
        p.display_name_utf8 = "Majiro";
        p.priority = 90;
        p.probe = [](void *, const char *path) -> int32_t {
            return path && mj_probe(path) ? 100 : 0;
        };
        p.create = [](void *media_host, const engine_runtime_host_v1_t *host,
                      const engine_create_desc_t *d, void **out) {
            if(!out)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            *out = nullptr;
            if(!d || d->struct_size < sizeof(*d) || !host ||
               host->struct_size < sizeof(*host) || !d->writable_path_utf8 ||
               !*d->writable_path_utf8)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            if(host->api_version != ENGINE_RUNTIME_PROVIDER_API_VERSION ||
               d->api_version != ENGINE_API_VERSION)
                return ENGINE_RESULT_NOT_SUPPORTED;
            try {
                auto i = std::make_unique<Instance>();
                i->host = *host;
                if (media_host)
                    i->host.reserved_ptr[1] = media_host;
                i->bank = (std::filesystem::u8path(d->writable_path_utf8) /
                           "savedata")
                              .u8string();
                *out = i.release();
                return ENGINE_RESULT_OK;
            } catch(...) {
                return ENGINE_RESULT_INTERNAL_ERROR;
            }
        };
        p.destroy = [](void *o) { delete static_cast<Instance *>(o); };
        p.set_option = [](void *o, const engine_option_t *opt) {
            if(!o || !opt || !opt->key_utf8 || !opt->value_utf8)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            try {
                if(!std::strcmp(opt->key_utf8, "majiro.font"))
                    static_cast<Instance *>(o)->font = opt->value_utf8;
#if defined(AETHER_MAJIRO_ANDROID)
                if(!std::strcmp(opt->key_utf8, "default_font"))
                    static_cast<Instance *>(o)->fallback_font = opt->value_utf8;
#endif
                if(!std::strcmp(opt->key_utf8, "majiro.encoding"))
                    static_cast<Instance *>(o)->encoding = opt->value_utf8;
                return ENGINE_RESULT_OK;
            } catch(...) {
                return ENGINE_RESULT_INTERNAL_ERROR;
            }
        };
        p.open_game = [](void *o, const char *root, const char *start) {
            if(!root || !o)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            auto &i = *static_cast<Instance *>(o);
            if(i.game) {
                i.checked(mj_close(i.game, i.error.data(), i.error.size()));
                i.game = nullptr;
            }
#if defined(AETHER_MAJIRO_FONT_ARCHIVE)
            constexpr MajiroFontArchive read_fonts = ReadMajiroFontArchive;
#else
            constexpr MajiroFontArchive read_fonts = nullptr;
#endif
            mj_install_cells(majiro_cell_open, majiro_cell_render, majiro_cell_close);
            i.game =
                mj_open(root, start, i.bank.c_str(), i.font.c_str(),
                        i.encoding.c_str(), read_fonts, i.error.data(), i.error.size());
#if defined(AETHER_MAJIRO_ANDROID)
            // ReMajiro prefers an edition font when the explicit font is empty.
            // Its system font paths do not include Android's fonts.
            if(!i.game && i.font.empty() && !i.fallback_font.empty() &&
               !std::strcmp(i.error.data(), "no usable CJK system font found; pass --font <TTF/TTC>")) {
                i.game = mj_open(root, start, i.bank.c_str(), i.fallback_font.c_str(),
                                 i.encoding.c_str(), read_fonts, i.error.data(), i.error.size());
            }
#endif
            i.last_frame = UINT64_MAX;
            i.rendered = false;
            if(i.game) {
                mj_set_client_size(i.game, i.client_width, i.client_height);
                InstallMajiroMedia(i.game, i.host);
            }
            return i.checked(i.game != nullptr);
        };
        p.tick = [](void *o, uint32_t) {
            return run(o, [](Instance &i) {
                if(!mj_tick(i.game, i.error.data(), i.error.size()))
                    return false;
                uint32_t width, height;
                uint64_t serial;
                mj_frame(i.game, &width, &height, &serial);
                i.rendered = serial != i.last_frame;
                i.last_frame = serial;
                std::array<char, 64> operation;
                std::array<char, 8192> argument;
                for(;;) {
                    const auto result = mj_take_request(i.game, operation.data(), operation.size(),
                                                        argument.data(), argument.size());
                    if(result == 0)
                        break;
                    if(result == 1 && i.host.platform_request)
                        i.host.platform_request(i.host.user_data,
                                                operation.data(),
                                                argument.data());
                    if(result > 1) {
                        try {
                            std::vector<char> name(result), payload(result);
                            if(mj_take_request(i.game, name.data(), name.size(), payload.data(), payload.size()) != 1)
                                return false;
                            if(i.host.platform_request)
                                i.host.platform_request(i.host.user_data, name.data(), payload.data());
                        } catch(const std::bad_alloc &) {
                            std::snprintf(i.error.data(), i.error.size(), "Insufficient memory for Majiro platform request");
                            return false;
                        }
                    }
                }
                return true;
            });
        };
        p.submit_platform_response = [](void *o, const char *op,
                                        const char *arg) {
            if(!o || !op || !arg)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            if(std::strcmp(op, "majiro_window_menu") == 0) {
                uint32_t id = 0;
                const char *end = arg + std::strlen(arg);
                const auto parsed = std::from_chars(arg, end, id);
                if(parsed.ec != std::errc{} || parsed.ptr != end)
                    return ENGINE_RESULT_INVALID_ARGUMENT;
                return run(o, [&](Instance &i) {
                    return mj_window_command(i.game, id, i.error.data(), i.error.size());
                });
            }
            if(std::strcmp(op, "runtime_form") == 0)
                return run(o, [&](Instance &i) {
                    return mj_answer_form(i.game, arg, i.error.data(), i.error.size());
                });
            if(std::strcmp(op, "majiro_export_text") == 0 ||
               std::strcmp(op, "majiro_external_save") == 0 ||
               std::strcmp(op, "majiro_external_load") == 0)
                return run(o, [&](Instance &i) {
                    return mj_answer_export(i.game, arg, i.error.data(),
                                            i.error.size());
                });
            if(std::strcmp(op, "majiro_message") == 0)
                return run(o, [&](Instance &i) {
                    return mj_answer_message(i.game, std::strcmp(arg, "1") == 0,
                                             i.error.data(), i.error.size());
                });
            if(std::strcmp(op, "text_input"))
                return ENGINE_RESULT_NOT_SUPPORTED;
            const char *text =
                std::strncmp(arg, "result=ok\t", 10) == 0 ? arg + 10 : "";
            return run(o, [&](Instance &i) {
                return mj_answer_dialog(i.game, text, i.error.data(),
                                        i.error.size());
            });
        };
        p.pause = [](void *o) {
            return run(o, [](Instance &i) {
                return mj_pause(i.game, true, i.error.data(), i.error.size());
            });
        };
        p.resume = [](void *o) {
            return run(o, [](Instance &i) {
                return mj_pause(i.game, false, i.error.data(), i.error.size());
            });
        };
        p.set_surface_size = [](void *o, uint32_t w, uint32_t h) {
            if(!o || !w || !h)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            auto &i = *static_cast<Instance *>(o);
            i.client_width = w;
            i.client_height = h;
            if(i.game)
                mj_set_client_size(i.game, w, h);
            return ENGINE_RESULT_OK;
        };
        p.get_frame_rendered_flag = [](void *o, uint32_t *out) {
            if(!out)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            return run(o, [&](Instance &i) {
                *out = i.rendered;
                return true;
            });
        };
        p.get_frame_desc = [](void *o, engine_frame_desc_t *d) {
            if(!d || d->struct_size < sizeof(*d))
                return ENGINE_RESULT_INVALID_ARGUMENT;
            return run(o, [&](Instance &i) {
                mj_frame(i.game, &d->width, &d->height, &d->frame_serial);
                d->stride_bytes = d->width * 4;
                d->pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
                return true;
            });
        };
        p.read_frame_rgba = [](void *o, void *dst, size_t size) {
            if(!dst)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            return run(o, [&](Instance &i) {
                return mj_read(i.game, static_cast<uint8_t *>(dst), size,
                               i.error.data(), i.error.size());
            });
        };
        p.send_input = [](void *o, const engine_input_event_t *e) {
            if(!e || e->struct_size < sizeof(*e) || !std::isfinite(e->x) ||
               !std::isfinite(e->y) || e->x < INT32_MIN || e->x > INT32_MAX ||
               e->y < INT32_MIN || e->y > INT32_MAX)
                return ENGINE_RESULT_INVALID_ARGUMENT;
            int value = e->button;
            if(e->type == ENGINE_INPUT_EVENT_KEY_DOWN ||
               e->type == ENGINE_INPUT_EVENT_KEY_UP)
                value = vk(e->key_code);
            if(e->type == ENGINE_INPUT_EVENT_POINTER_SCROLL)
                value = (e->delta_y > 0) - (e->delta_y < 0);
            return run(o, [&](Instance &i) {
                return mj_input(i.game, e->type, int32_t(e->x), int32_t(e->y),
                                value, i.error.data(), i.error.size());
            });
        };
        p.get_plugin_debug_info = [](void *o, char *out, uint32_t n,
                                     uint32_t *written) {
            auto *i = static_cast<Instance *>(o);
            if(!i || !i->game)
                return ENGINE_RESULT_INVALID_STATE;
            auto length = mj_debug(i->game, out, n);
            if(written)
                *written = static_cast<uint32_t>(length);
            return out && n > length ? ENGINE_RESULT_OK
                                     : ENGINE_RESULT_INVALID_ARGUMENT;
        };
        p.get_renderer_info = [](void *, char *out, uint32_t n) {
            static constexpr char name[] = "Majiro wgpu RGBA8888";
            if(!out || n < sizeof(name))
                return ENGINE_RESULT_INVALID_ARGUMENT;
            std::memcpy(out, name, sizeof(name));
            return ENGINE_RESULT_OK;
        };
        p.get_last_error = [](void *o) -> const char * {
            return o ? static_cast<Instance *>(o)->error.data()
                     : "invalid Majiro instance";
        };
        return p;
    }
} // namespace
extern "C" const engine_runtime_provider_v1_t *AetherMajiroProvider() {
    static const auto provider = descriptor();
    return &provider;
}
