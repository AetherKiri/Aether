#include "runtime_player.h"

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_playback.h"
#include "aether/native_host/runtime_session.h"

#include <cstring>
#include <exception>
#include <filesystem>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#ifdef AETHER_FLUTTER_LINUX_ENTISGLS
#include "entis_gl_context.h"
#endif

namespace {

namespace routing = aether::native_host;

enum class GameChooser { Folder, LaunchFile, KiriKiriArchive };

struct RuntimePixels {
  std::mutex mutex;
  std::vector<uint8_t> pending;
  std::vector<uint8_t> copied;
  uint32_t width = 0;
  uint32_t height = 0;
};

struct RuntimeTexture {
  FlPixelBufferTexture parent_instance;
  RuntimePixels* pixels;
};

struct RuntimeTextureClass {
  FlPixelBufferTextureClass parent_class;
};

G_DEFINE_TYPE(RuntimeTexture, runtime_texture, fl_pixel_buffer_texture_get_type())

gboolean copy_pixels(FlPixelBufferTexture* texture, const uint8_t** buffer,
                     uint32_t* width, uint32_t* height, GError**) {
  auto& pixels = *reinterpret_cast<RuntimeTexture*>(texture)->pixels;
  std::lock_guard lock(pixels.mutex);
  if (pixels.pending.empty()) return FALSE;
  // Flutter consumes the previous buffer before its next copy_pixels call.
  pixels.copied = pixels.pending;
  *buffer = pixels.copied.data();
  *width = pixels.width;
  *height = pixels.height;
  return TRUE;
}

void runtime_texture_init(RuntimeTexture* self) {
  self->pixels = new RuntimePixels();
}

void runtime_texture_class_init(RuntimeTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = copy_pixels;
  G_OBJECT_CLASS(klass)->finalize = [](GObject* object) {
    delete reinterpret_cast<RuntimeTexture*>(object)->pixels;
    G_OBJECT_CLASS(runtime_texture_parent_class)->finalize(object);
  };
}

FlValue* field(FlValue* args, const char* key) {
  return args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
             ? fl_value_lookup_string(args, key)
             : nullptr;
}

const char* string_value(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : "";
}

int64_t int_value(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? fl_value_get_int(value)
             : 0;
}

double coordinate(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT
             ? fl_value_get_float(value)
             : int_value(value);
}

bool bool_value(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL &&
         fl_value_get_bool(value);
}

void set_string(FlValue* map, const char* key, const char* value) {
  fl_value_set_string_take(map, key, fl_value_new_string(value));
}

void set_int(FlValue* map, const char* key, int64_t value) {
  fl_value_set_string_take(map, key, fl_value_new_int(value));
}

FlValue* string_list(const std::vector<std::string>& strings) {
  FlValue* list = fl_value_new_list();
  for (const auto& value : strings) {
    fl_value_append_take(list, fl_value_new_string(value.c_str()));
  }
  return list;
}

void succeed(FlMethodCall* call, FlValue* value = nullptr) {
  fl_method_call_respond_success(call, value, nullptr);
}

void fail(FlMethodCall* call, const char* code, const char* message,
          FlValue* details = nullptr) {
  fl_method_call_respond_error(call, code, message, details, nullptr);
}

class RuntimePlayer {
 public:
  RuntimePlayer(GtkWindow* window, FlEngine* engine, bool renpy) : window_(window), renpy_(renpy) {
    registrar_ = FL_TEXTURE_REGISTRAR(
        g_object_ref(fl_engine_get_texture_registrar(engine)));
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel_ = fl_method_channel_new(fl_engine_get_binary_messenger(engine),
                                     "aether/runtime_player", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel_, handle_call, this, nullptr);
    g_autofree char* storage =
        g_build_filename(g_get_user_data_dir(), "aether-flutter", nullptr);
    storage_ = storage;
    g_autofree char* executable = g_file_read_link("/proc/self/exe", nullptr);
    if (executable) {
      g_autofree char* bundle = g_path_get_dirname(executable);
      g_autofree char* font =
          g_build_filename(bundle, "data", "aetherkiri-runtime-cjk.otf", nullptr);
      font_ = font;
    }
  }

  ~RuntimePlayer() {
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
    finish_chooser(GTK_RESPONSE_CANCEL);
    close();
    aether_runtime_playback_destroy(player_);
    g_object_unref(channel_);
    g_object_unref(registrar_);
  }

 private:
  // The completion owns this object. Closing detaches it from its session
  // before cancelling the call, so a late reply cannot reach a new player.
  struct PromptReply {
    RuntimePlayer* owner;
    std::string operation;
    GCancellable* cancellable = g_cancellable_new();
    ~PromptReply() { g_object_unref(cancellable); }
  };

  static void handle_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    auto& self = *static_cast<RuntimePlayer*>(data);
    try {
      self.dispatch(call);
    } catch (const std::exception& error) {
      fail(call, "runtime_player", error.what());
    }
  }

  template <typename Operation>
  auto with_session_graphics(Operation operation) {
#ifdef AETHER_FLUTTER_LINUX_ENTISGLS
    if (runtime_ == "entisgls") {
      auto binding = entis_graphics_.Activate();
      return operation();
    }
#endif
    return operation();
  }

  void dispatch(FlMethodCall* call) {
    const std::string method = fl_method_call_get_name(call);
    FlValue* args = fl_method_call_get_args(call);
    const char* path = string_value(field(args, "path"));
    if (method == "loadShell" || method == "saveShell") {
      shell_storage(call, method == "saveShell", args);
    } else if (method == "chooseFolder") {
      choose_location(call, GameChooser::Folder, path);
    } else if (method == "chooseLaunchFile") {
      choose_location(call, GameChooser::LaunchFile, path);
    } else if (method == "chooseArchive") {
      choose_location(call, GameChooser::KiriKiriArchive, path);
    } else if (method == "inspect" || method == "launchFileOptions" ||
               method == "validateLaunchFile") {
      inspect(call, method, args, path);
    } else if (method == "nativeSessions") {
      g_autoptr(FlValue) result = fl_value_new_list();
      for (size_t i = 0; i < aether_runtime_playback_provider_count(); ++i) {
        fl_value_append_take(result,
            fl_value_new_string(aether_runtime_playback_provider_at(i)));
      }
      succeed(call, result);
    } else if (method == "open") {
      open(call, path, string_value(field(args, "launchFile")),
           string_value(field(args, "runtime")),
           string_value(field(args, "pluginLoadMode")));
    } else if (method == "runtimePlatformReady") {
      if (uses_platform_ui_ && int_value(args) == generation_) platform_ready_ = true;
      succeed(call);
    } else if (method == "close") {
      close();
      succeed(call);
    } else if (method == "setPaused") {
      if (texture_ && !with_session_graphics([&] {
            return aether_runtime_playback_set_paused(player_, bool_value(args));
          })) {
        fail(call, "runtime_player", player_error());
        return;
      }
      succeed(call);
    } else if (method == "input") {
      input(args);
      succeed(call);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
    }
  }

  void shell_storage(FlMethodCall* call, bool save, FlValue* args) {
    g_autofree char* path = g_build_filename(storage_.c_str(), "shell.json", nullptr);
    g_autoptr(GError) error = nullptr;
    if (!save) {
      g_autofree char* json = nullptr;
      if (!g_file_get_contents(path, &json, nullptr, &error)) {
        if (g_error_matches(error, G_FILE_ERROR, G_FILE_ERROR_NOENT)) {
          succeed(call);
        } else {
          fail(call, "shell_storage", error->message);
        }
        return;
      }
      if (!g_utf8_validate(json, -1, nullptr)) {
        fail(call, "shell_storage", "The library file is not valid UTF-8.");
        return;
      }
      g_autoptr(FlValue) result = fl_value_new_string(json);
      succeed(call, result);
      return;
    }
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_STRING) {
      fail(call, "invalid_settings", "The library data must be a JSON string.");
      return;
    }
    if (g_mkdir_with_parents(storage_.c_str(), 0700) != 0) {
      fail(call, "shell_storage", "Could not create the library directory.");
      return;
    }
    if (!g_file_set_contents(path, fl_value_get_string(args), -1, &error)) {
      fail(call, "shell_storage", error->message);
      return;
    }
    succeed(call);
  }

  void choose_location(FlMethodCall* call, GameChooser kind, const char* path) {
    if (chooser_) {
      fail(call, "picker_busy", "A file chooser is already open.");
      return;
    }
    const bool folder = kind == GameChooser::Folder;
    const bool archive = kind == GameChooser::KiriKiriArchive;
    const char* title = folder ? "Choose a game folder" : "Choose a launch file";
    if (archive) title = "Choose a KiriKiri XP3 archive";
    chooser_ = gtk_file_chooser_native_new(
        title, window_,
        folder ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER : GTK_FILE_CHOOSER_ACTION_OPEN,
        nullptr, nullptr);
    auto* chooser = GTK_FILE_CHOOSER(chooser_);
    gtk_file_chooser_set_local_only(chooser, TRUE);
    if (*path) gtk_file_chooser_set_current_folder(chooser, path);
    if (archive) {
      auto* filter = gtk_file_filter_new();
      gtk_file_filter_set_name(filter, "KiriKiri XP3 archives");
      for (const auto* pattern : {"*.xp3", "*.xP3", "*.Xp3", "*.XP3"}) {
        gtk_file_filter_add_pattern(filter, pattern);
      }
      gtk_file_chooser_add_filter(chooser, filter);
    }
    chooser_call_ = FL_METHOD_CALL(g_object_ref(call));
    chooser_kind_ = kind;
    g_signal_connect(chooser_, "response", G_CALLBACK(+[](GtkNativeDialog*, gint response,
                                                          gpointer data) {
      static_cast<RuntimePlayer*>(data)->finish_chooser(response);
    }), this);
    gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(chooser_), TRUE);
    gtk_native_dialog_show(GTK_NATIVE_DIALOG(chooser_));
  }

  void finish_chooser(gint response) {
    if (!chooser_) return;
    g_autoptr(FlValue) result = nullptr;
    if (response == GTK_RESPONSE_ACCEPT) {
      g_autofree char* path = gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(chooser_));
      const bool valid_path = path && g_utf8_validate(path, -1, nullptr);
      if (!valid_path) {
        fail(chooser_call_, "invalid_path", "The selected path is not available in UTF-8.");
      } else if (chooser_kind_ == GameChooser::KiriKiriArchive &&
                 (g_ascii_strcasecmp(std::filesystem::path(path).extension().c_str(), ".xp3") != 0 ||
                  !g_file_test(path, G_FILE_TEST_IS_REGULAR))) {
        fail(chooser_call_, "invalid_archive", "Choose a local KiriKiri XP3 archive.");
      } else {
        if (chooser_kind_ == GameChooser::LaunchFile) {
          result = fl_value_new_string(path);
        } else {
          result = fl_value_new_map();
          set_string(result, "path", path);
        }
        succeed(chooser_call_, result);
      }
    } else {
      succeed(chooser_call_);
    }
    g_signal_handlers_disconnect_by_data(chooser_, this);
    gtk_native_dialog_hide(GTK_NATIVE_DIALOG(chooser_));
    g_clear_object(&chooser_);
    g_clear_object(&chooser_call_);
  }

  void inspect(FlMethodCall* call, const std::string& method, FlValue* args,
               const char* path) {
    const auto& files = aether::game_detection::DiskFiles();
    g_autoptr(FlValue) result = fl_value_new_map();
    if (method == "validateLaunchFile") {
      std::string selected = string_value(field(args, "selectedPath"));
      const char* suggestion = string_value(field(args, "suggestion"));
      if (*suggestion) {
        selected = (std::filesystem::u8path(path) / std::filesystem::u8path(suggestion)).u8string();
      }
      const auto validated = routing::ValidateGameLaunchFile(files, path, selected);
      set_string(result, "reason", routing::LaunchReasonName(validated.reason));
      set_string(result, "launchFile", validated.relative.c_str());
      succeed(call, result);
      return;
    }
    const auto& sessions = routing::RegisterProviders();
    const routing::LaunchCapabilities capabilities{
        routing::RegisteredLaunchProviders(), sessions,
        renpy_ ? std::vector<std::string>{"renpy"} : std::vector<std::string>{}, true};
    const routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
    if (method == "launchFileOptions") {
      const auto options = routing::GameLaunchFileOptions(environment, path);
      fl_value_set_string_take(result, "canSelect", fl_value_new_bool(options.can_select));
      fl_value_set_string_take(result, "suggestions", string_list(options.suggestions));
      succeed(call, result);
      return;
    }
    const auto info = routing::InspectGameImport(
        environment, path, string_value(field(args, "previousRuntime")));
    if (!info) {
      succeed(call);
      return;
    }
    set_string(result, "title", info->title.empty() ? "Game" : info->title.c_str());
    set_string(result, "runtime", info->metadata.engine.c_str());
    fl_value_set_string_take(result, "metadataSignals", string_list(info->metadata.signals));
    fl_value_set_string_take(result, "canPlay",
                            fl_value_new_bool(info->route.host == routing::LaunchHost::Native ||
                                              info->route.host == routing::LaunchHost::Dedicated));
    set_string(result, "routeReason", routing::LaunchReasonName(info->route.reason));
    if (!info->launch_file.empty()) set_string(result, "launchFile", info->launch_file.c_str());
    succeed(call, result);
  }

  const char* player_error() const {
    const char* detail = aether_runtime_playback_error(player_);
    return detail && *detail ? detail : "Could not play the game.";
  }

  void open(FlMethodCall* call, const char* path, const char* launch_file,
            const char* previous_runtime, const char* plugin_load_mode) {
    close();
    if (!claim_linux_player(window_, this)) {
      fail(call, "runtime_player", "Another player is open.");
      return;
    }
    if (!player_) player_ = aether_runtime_playback_create();
    if (!player_) {
      release_linux_player(window_, this);
      fail(call, "runtime_player", "Could not create the playback session.");
      return;
    }
    aether_runtime_playback_set_kirikiri_plugin_load_mode(player_, plugin_load_mode);
    const bool opened = aether_runtime_playback_open_library_game(
        player_, path, launch_file, storage_.c_str(), font_.c_str(), nullptr,
        previous_runtime);
    g_autoptr(FlValue) route = nullptr;
    aether_runtime_launch_info info{};
    if (aether_runtime_playback_launch_info(player_, &info)) {
      route = fl_value_new_map();
      runtime_ = info.runtime;
      uses_platform_ui_ = runtime_ == "minori" || runtime_ == "systemnnn" ||
                          runtime_ == "xsystem4" || runtime_ == "entisgls";
      set_string(route, "runtime", info.runtime);
      set_string(route, "host", info.host);
      set_string(route, "reason", info.reason);
    }
    if (!opened) {
      fail(call, "runtime_player", player_error(), route);
      close();
      return;
    }
    if (runtime_ == "systemnnn" || runtime_ == "entisgls") {
      if (auto* surface = gtk_widget_get_window(GTK_WIDGET(window_))) {
        original_fullscreen_ = (gdk_window_get_state(surface) & GDK_WINDOW_STATE_FULLSCREEN) != 0;
      }
    }
    texture_ = create_runtime_pixel_texture();
    if (!fl_texture_registrar_register_texture(registrar_, texture_)) {
      fail(call, "runtime_player", "Could not register the playback texture.", route);
      g_clear_object(&texture_);
      close();
      return;
    }
    // A provider can take longer than the timer interval to render. Let Flutter
    // deliver method responses and paint before dispatching another tick.
    timer_ = g_timeout_add_full(G_PRIORITY_DEFAULT_IDLE, 16, +[](gpointer data) {
      return static_cast<RuntimePlayer*>(data)->tick();
    }, this, nullptr);
    g_autoptr(FlValue) result = fl_value_new_map();
    set_int(result, "textureId", fl_texture_get_id(texture_));
    set_int(result, "session", ++generation_);
    // The runtime can request platform services before its first frame.
    // Wait for Dart to record this session before delivering the request.
    if (uses_platform_ui_) {
      fl_value_set_string_take(result, "requiresPlatformReady", fl_value_new_bool(true));
    }
    if (runtime_ == "minori") set_string(result, "overlayFontPath", font_.c_str());
    if (route) fl_value_set_string(result, "route", route);
    succeed(call, result);
  }

  void close() {
    if (auto* prompt = std::exchange(pending_prompt_, nullptr)) {
      prompt->owner = nullptr;
      g_cancellable_cancel(prompt->cancellable);
    }
    uses_platform_ui_ = false;
    platform_ready_ = false;
    if (timer_) {
      g_source_remove(timer_);
      timer_ = 0;
    }
    if (player_) with_session_graphics([&] { aether_runtime_playback_close(player_); });
#ifdef AETHER_FLUTTER_LINUX_ENTISGLS
    entis_graphics_.Reset();
#endif
    runtime_.clear();
    if (texture_) {
      fl_texture_registrar_unregister_texture(registrar_, texture_);
      g_clear_object(&texture_);
    }
    last_frame_ = {};
    if (const auto original = std::exchange(original_fullscreen_, std::nullopt);
        original && window_mode_requested_ && !gtk_widget_in_destruction(GTK_WIDGET(window_))) {
      set_fullscreen(*original);
    }
    window_mode_requested_ = false;
    release_linux_player(window_, this);
  }

  gboolean tick() {
    const auto state = with_session_graphics([&] { return aether_runtime_playback_tick(player_); });
    if (state == AETHER_RUNTIME_FAILED) return finish(player_error());
    if (state == AETHER_RUNTIME_FINISHED) return finish(nullptr);
    if (state == AETHER_RUNTIME_PLAYING) {
      publish_frame();
      if (platform_ready_ && !pending_prompt_) return poll_platform_request();
    }
    return G_SOURCE_CONTINUE;
  }

  gboolean finish(const char* error) {
    g_autoptr(FlValue) message = error ? fl_value_new_string(error) : nullptr;
    timer_ = 0;
    close();
    fl_method_channel_invoke_method(channel_, "ended", message, nullptr, nullptr, nullptr);
    return G_SOURCE_REMOVE;
  }

  gboolean poll_platform_request() {
    aether_runtime_platform_request request{};
    if (!aether_runtime_playback_poll_platform_request(player_, &request)) {
      return G_SOURCE_CONTINUE;
    }
    const std::string operation = request.operation;
    if (operation == "dialog") {
      g_autoptr(FlValue) payload = fl_value_new_map();
      set_string(payload, "argument", request.argument);
      request_prompt("runtimeDialog", operation, payload);
    } else if (operation == "text_input") {
      g_auto(GStrv) fields = g_strsplit(request.argument, "\t", 3);
      if (g_strv_length(fields) == 3) {
        g_autoptr(FlValue) payload = fl_value_new_map();
        set_string(payload, "title", fields[0]);
        set_string(payload, "prompt", fields[1]);
        set_string(payload, "initial", fields[2]);
        request_prompt("textInput", operation, payload);
      } else {
        aether_runtime_playback_submit_platform_response(player_, request.operation, "result=cancel");
      }
    } else if (operation == "minori_select" || operation == "runtime_overlay") {
      g_autoptr(FlJsonMessageCodec) codec = fl_json_message_codec_new();
      g_autoptr(FlValue) payload = fl_json_message_codec_decode(codec, request.argument, nullptr);
      if (operation == "minori_select") {
        auto* options = field(payload, "options");
        if (options && fl_value_get_type(options) == FL_VALUE_TYPE_LIST) {
          request_prompt("choices", operation, payload);
        } else {
          aether_runtime_playback_submit_platform_response(player_, request.operation, "index=-1");
        }
      } else if (payload && fl_value_get_type(payload) == FL_VALUE_TYPE_MAP) {
        set_int(payload, "session", generation_);
        fl_method_channel_invoke_method(channel_, "runtimeOverlay", payload, nullptr, nullptr, nullptr);
      }
    } else if (operation == "runtime_window_mode" && original_fullscreen_) {
      const bool fullscreen = std::strcmp(request.argument, "fullscreen") == 0;
      if (fullscreen || std::strcmp(request.argument, "windowed") == 0) {
        window_mode_requested_ = true;
        set_fullscreen(fullscreen);
      }
    } else if (operation == "runtime_open_url" && runtime_ == "systemnnn" && original_fullscreen_) {
      g_autoptr(GSocketConnectable) url = g_network_address_parse_uri(request.argument, 0, nullptr);
      if (url) {
        auto* address = G_NETWORK_ADDRESS(url);
        const char* scheme = g_network_address_get_scheme(address);
        const char* host = g_network_address_get_hostname(address);
        if (host && *host && (g_strcmp0(scheme, "http") == 0 || g_strcmp0(scheme, "https") == 0)) {
          gtk_show_uri_on_window(window_, request.argument, GDK_CURRENT_TIME, nullptr);
        }
      }
    } else if (operation == "runtime_cursor_visible" && runtime_ == "entisgls") {
      g_autoptr(FlValue) payload = fl_value_new_map();
      set_int(payload, "session", generation_);
      fl_value_set_string_take(payload, "visible",
                              fl_value_new_bool(std::strcmp(request.argument, "visible=0") != 0));
      fl_method_channel_invoke_method(channel_, "cursorVisibility", payload, nullptr, nullptr, nullptr);
    } else if (operation == "runtime_end") {
      return finish(nullptr);
    }
    return G_SOURCE_CONTINUE;
  }

  void set_fullscreen(bool fullscreen) {
    if (fullscreen) gtk_window_fullscreen(window_);
    else gtk_window_unfullscreen(window_);
  }

  void request_prompt(const char* method, const std::string& operation, FlValue* payload) {
    set_int(payload, "session", generation_);
    pending_prompt_ = new PromptReply{this, operation};
    fl_method_channel_invoke_method(
        channel_, method, payload, pending_prompt_->cancellable,
        +[](GObject* channel, GAsyncResult* result, gpointer data) {
          std::unique_ptr<PromptReply> prompt(static_cast<PromptReply*>(data));
          if (!prompt->owner) return;
          auto& owner = *prompt->owner;
          owner.pending_prompt_ = nullptr;
          g_autoptr(FlMethodResponse) reply =
              fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(channel), result, nullptr);
          FlValue* value = reply ? fl_method_response_get_result(reply, nullptr) : nullptr;
          const auto& operation = prompt->operation;
          std::string response;
          if (operation == "dialog") {
            response = bool_value(value) ? "result=1&text=" : "result=0&text=";
          } else if (operation == "text_input") {
            response = value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
                           ? std::string("result=ok\t") + fl_value_get_string(value)
                           : "result=cancel";
          } else {
            const int64_t choice = value && fl_value_get_type(value) == FL_VALUE_TYPE_INT
                                       ? fl_value_get_int(value) : -1;
            response = "index=" + std::to_string(choice);
          }
          aether_runtime_playback_submit_platform_response(
              owner.player_, operation.c_str(), response.c_str());
        },
        pending_prompt_);
  }

  void publish_frame() {
    engine_frame_desc_t frame{};
    const uint64_t* serial = last_frame_.width ? &last_frame_.frame_serial : nullptr;
    const auto* bytes = aether_runtime_playback_read_frame(player_, serial, &frame);
    const size_t row_bytes = static_cast<size_t>(frame.width) * 4;
    if (!bytes || !frame.width || !frame.height || frame.stride_bytes < row_bytes) return;
    auto& pixels = *reinterpret_cast<RuntimeTexture*>(texture_)->pixels;
    {
      std::lock_guard lock(pixels.mutex);
      pixels.pending.resize(row_bytes * frame.height);
      for (size_t row = 0; row < frame.height; ++row) {
        std::memcpy(pixels.pending.data() + row * row_bytes,
                    bytes + row * frame.stride_bytes, row_bytes);
      }
      pixels.width = frame.width;
      pixels.height = frame.height;
    }
    fl_texture_registrar_mark_texture_frame_available(registrar_, texture_);
    if (last_frame_.width != frame.width || last_frame_.height != frame.height) {
      g_autoptr(FlValue) size = fl_value_new_map();
      set_int(size, "width", frame.width);
      set_int(size, "height", frame.height);
      fl_method_channel_invoke_method(channel_, "frameSize", size, nullptr, nullptr, nullptr);
    }
    last_frame_ = frame;
  }

  void input(FlValue* args) {
    if (!player_) return;
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = int_value(field(args, "type"));
    event.key_code = int_value(field(args, "key"));
    event.unicode_codepoint = int_value(field(args, "unicode"));
    event.x = coordinate(field(args, "x"));
    event.y = coordinate(field(args, "y"));
    event.delta_y = coordinate(field(args, "scroll"));
    event.button = int_value(field(args, "button"));
    event.pointer_id = int_value(field(args, "pointer"));
    event.modifiers = int_value(field(args, "modifiers"));
    if (bool_value(field(args, "cancelled"))) {
      event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    }
    with_session_graphics([&] { aether_runtime_playback_input(player_, &event); });
  }

  GtkWindow* const window_;
  const bool renpy_;
  FlTextureRegistrar* registrar_ = nullptr;
  FlMethodChannel* channel_ = nullptr;
  GtkFileChooserNative* chooser_ = nullptr;
  FlMethodCall* chooser_call_ = nullptr;
  GameChooser chooser_kind_ = GameChooser::Folder;
  aether_runtime_playback* player_ = nullptr;
  bool uses_platform_ui_ = false;
  bool platform_ready_ = false;
  std::optional<bool> original_fullscreen_;
  bool window_mode_requested_ = false;
  PromptReply* pending_prompt_ = nullptr;
  FlTexture* texture_ = nullptr;
  guint timer_ = 0;
  int64_t generation_ = 0;
  engine_frame_desc_t last_frame_{};
#ifdef AETHER_FLUTTER_LINUX_ENTISGLS
  EntisGlContext entis_graphics_;
#endif
  std::string runtime_;
  std::string storage_;
  std::string font_;
};

}  // namespace

FlTexture* create_runtime_pixel_texture() {
  return FL_TEXTURE(g_object_new(runtime_texture_get_type(), nullptr));
}

void update_runtime_pixel_texture(FlTexture* texture, uint32_t width, uint32_t height,
                                  std::vector<uint8_t> bytes) {
  auto& pixels = *reinterpret_cast<RuntimeTexture*>(texture)->pixels;
  std::lock_guard lock(pixels.mutex);
  pixels.pending = std::move(bytes);
  pixels.width = width;
  pixels.height = height;
}

bool claim_linux_player(GtkWindow* window, gpointer player) {
  const auto owner = g_object_get_data(G_OBJECT(window), "aether-linux-player");
  if (owner && owner != player) return false;
  g_object_set_data(G_OBJECT(window), "aether-linux-player", player);
  return true;
}

void release_linux_player(GtkWindow* window, gpointer player) {
  if (g_object_get_data(G_OBJECT(window), "aether-linux-player") == player) {
    g_object_set_data(G_OBJECT(window), "aether-linux-player", nullptr);
  }
}

void register_runtime_player(GtkWindow* window, FlEngine* engine, bool renpy) {
  g_signal_connect(window, "destroy", G_CALLBACK(+[](GtkWidget*, gpointer data) {
    delete static_cast<RuntimePlayer*>(data);
  }), new RuntimePlayer(window, engine, renpy));
}
