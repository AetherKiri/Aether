#include "flash_library.h"

#include "flash_catalog.h"
#include "runtime_player.h"

#ifdef AETHER_FLUTTER_LINUX_FLASH
#include "aether/native_host/flash_session.h"

#include <SDL.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cstring>
#endif

#include <chrono>
#include <condition_variable>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <thread>
#include <utility>
#include <vector>

namespace {
using nlohmann::json;
using Clock = std::chrono::steady_clock;
using Call = std::shared_ptr<FlMethodCall>;

constexpr auto kPlaybackError = "flash_playback_failed";
constexpr auto kLocationError = "video_location_unavailable";

struct Request {
  Call call;
  std::string operation;
  std::string source;
  std::string relative;
  std::string text;
  bool flag = false;
  double x = 0;
  double y = 0;
  uint32_t kind = 0;
  uint32_t code = 0;
  uint32_t unicode = 0;
};

struct Reply {
  Call call;
  std::string operation;
  json value;
  const char* code = nullptr;
  std::string error;
};

struct Picture {
  std::vector<uint8_t> pixels;
  uint32_t width;
  uint32_t height;
};

struct Results {
  std::deque<Reply> replies;
  std::optional<Picture> frame;
};

#ifdef AETHER_FLUTTER_LINUX_FLASH
std::filesystem::path open_save_bank(const std::filesystem::path& movie) {
  namespace fs = std::filesystem;
  const auto parent = fs::canonical(movie.parent_path()) / "savedata";
  const auto bank = parent / "flash";
  // Godot rejects linked bank entries and verifies that it can write saves
  // before opening the movie. Keep the same rule for existing and new banks.
  if (fs::is_symlink(parent) || fs::is_symlink(bank)) {
    throw std::runtime_error("The Flash save directory contains a symbolic link.");
  }
  fs::create_directories(bank);
  for (const auto& entry : fs::recursive_directory_iterator(bank)) {
    if (entry.is_symlink()) {
      throw std::runtime_error("The Flash save directory contains a symbolic link.");
    }
  }
  auto probe = (bank / ".aether-save-write-XXXXXX").string();
  const int fd = g_mkstemp(probe.data());
  if (fd < 0) throw std::runtime_error("The Flash save directory is not writable.");
  const bool closed = ::close(fd) == 0;
  if (::unlink(probe.c_str()) != 0 || !closed) {
    throw std::runtime_error("Could not write to the Flash save directory.");
  }
  return bank;
}

class Playback {
 public:
  explicit Playback(const FlashCatalog& catalog)
      : catalog_(catalog),
        native_(nullptr, aether_flash_session_destroy) {}
  ~Playback() { close(); }

  bool available() {
    if (!available_) available_ = aether_flash_session_renderer_available();
    return *available_;
  }

  void open(const Request& request) {
    close();
    const auto movie = catalog_.movie(request.source, request.relative);
    const auto bank = open_save_bank(movie);
    g_autofree char* executable = g_file_read_link("/proc/self/exe", nullptr);
    const auto font = executable ? std::filesystem::path(executable).parent_path() /
                                     "data/aetherkiri-runtime-cjk.otf"
                                 : std::filesystem::path{};
    native_.reset(aether_flash_session_create());
    if (!native_ || !aether_flash_session_open(native_.get(), movie.c_str(), bank.c_str(),
                                               catalog_.legacy_bank().c_str(), font.c_str())) {
      error_ = native_error();
      close();
      throw std::runtime_error(error_);
    }
    last_tick_ = Clock::now();
    if (SDL_InitSubSystem(SDL_INIT_AUDIO) == 0) {
      audio_initialized_ = true;
      SDL_AudioSpec wanted{};
      wanted.freq = 44100;
      wanted.channels = 2;
      wanted.format = AUDIO_F32SYS;
      wanted.samples = 512;
      audio_ = SDL_OpenAudioDevice(nullptr, 0, &wanted, nullptr, 0);
      if (audio_) SDL_PauseAudioDevice(audio_, 0);
    }
  }

  void close() {
    if (audio_) SDL_CloseAudioDevice(std::exchange(audio_, 0));
    if (std::exchange(audio_initialized_, false)) SDL_QuitSubSystem(SDL_INIT_AUDIO);
    native_.reset();
    frame_ = {};
    paused_ = false;
    foreground_ = true;
  }

  bool ticking() const { return native_ && !paused_ && foreground_ && error_.empty(); }

  json state() const {
    if (!error_.empty()) throw std::runtime_error(error_);
    return {{"width", frame_.width}, {"height", frame_.height}, {"paused", paused_}};
  }

  void pause(bool pause) {
    paused_ = pause;
    update_pause();
  }

  void foreground(bool foreground) {
    foreground_ = foreground;
    update_pause();
  }

  void input(const Request& request) {
    if (!ticking() || request.kind < AETHER_FLASH_KEY_DOWN ||
        request.kind > AETHER_FLASH_TEXT) return;
    aether_flash_session_input(native_.get(), static_cast<aether_flash_input_kind>(request.kind),
                               request.x, request.y, request.code, request.unicode);
  }

  std::optional<Picture> publish_frame() {
    aether_flash_frame next{};
    const auto* data = aether_flash_session_frame(native_.get(), &next);
    const size_t line = static_cast<size_t>(next.width) * 4;
    if (!data || !line || !next.height || next.stride_bytes < line ||
        (frame_.width && frame_.serial == next.serial)) return std::nullopt;
    Picture frame{std::vector<uint8_t>(line * next.height), next.width, next.height};
    for (uint32_t row = 0; row < next.height; ++row) {
      std::memcpy(frame.pixels.data() + row * line, data + row * next.stride_bytes, line);
    }
    frame_ = next;
    return frame;
  }

  bool step() {
    const auto now = Clock::now();
    const double elapsed = std::chrono::duration<double, std::milli>(now - last_tick_).count();
    last_tick_ = now;
    if (!aether_flash_session_tick(native_.get(), std::min(elapsed, 100.0))) {
      error_ = native_error();
      if (audio_) SDL_PauseAudioDevice(audio_, 1);
      return false;
    }
    if (audio_) {
      std::array<float, 1024> block{};
      for (unsigned i = 0; i < 3 && SDL_GetQueuedAudioSize(audio_) < 3 * sizeof(block); ++i) {
        if (!aether_flash_session_audio(native_.get(), block.data(), block.size() / 2) ||
            SDL_QueueAudio(audio_, block.data(), sizeof(block)) != 0) break;
      }
    }
    return true;
  }

  void reset_error() { error_.clear(); }

 private:
  void update_pause() {
    if (!native_) return;
    const bool suspended = paused_ || !foreground_;
    aether_flash_session_set_paused(native_.get(), suspended);
    if (audio_) {
      SDL_PauseAudioDevice(audio_, suspended);
      if (suspended) SDL_ClearQueuedAudio(audio_);
    }
    last_tick_ = Clock::now();
  }

  std::string native_error() const {
    const auto* text = aether_flash_session_error(native_.get());
    return text && *text ? text : "Could not play this Flash title.";
  }

  const FlashCatalog& catalog_;
  std::unique_ptr<aether_flash_session, decltype(&aether_flash_session_destroy)> native_;
  std::optional<bool> available_;
  SDL_AudioDeviceID audio_ = 0;
  bool audio_initialized_ = false;
  bool foreground_ = true;
  bool paused_ = false;
  Clock::time_point last_tick_{};
  aether_flash_frame frame_{};
  std::string error_;
};
#endif  // AETHER_FLUTTER_LINUX_FLASH

class Worker {
 public:
  explicit Worker(const char* data_directory)
      : catalog_(data_directory),
#ifdef AETHER_FLUTTER_LINUX_FLASH
        playback_(catalog_),
#endif
        thread_([this] { run(); }) {}

  ~Worker() {
    {
      std::lock_guard lock(mutex_);
      stopping_ = true;
      requests_.clear();
    }
    ready_.notify_one();
    thread_.join();
  }

  void post(Request request) {
    {
      std::lock_guard lock(mutex_);
      requests_.push_back(std::move(request));
    }
    ready_.notify_one();
  }

  Results collect() {
    std::lock_guard lock(mutex_);
    return std::exchange(results_, {});
  }

 private:
  void run() {
#ifdef AETHER_FLUTTER_LINUX_FLASH
    auto next_frame = Clock::now();
#endif
    while (true) {
      std::deque<Request> requests;
      {
        std::unique_lock lock(mutex_);
        const auto ready = [&] { return stopping_ || !requests_.empty(); };
#ifdef AETHER_FLUTTER_LINUX_FLASH
        if (playback_.ticking()) {
          ready_.wait_until(lock, next_frame, ready);
        } else
#endif
        {
          ready_.wait(lock, ready);
        }
        if (stopping_) break;
        requests.swap(requests_);
      }
      for (const auto& request : requests) dispatch(request);
#ifdef AETHER_FLUTTER_LINUX_FLASH
      if (playback_.ticking() && Clock::now() >= next_frame) {
        next_frame = Clock::now() + std::chrono::milliseconds(16);
        if (playback_.step()) publish();
      }
#endif
    }
#ifdef AETHER_FLUTTER_LINUX_FLASH
    playback_.close();
#endif
  }

  void dispatch(const Request& request) {
    Reply reply{request.call, request.operation, nullptr, nullptr, {}};
    const auto& op = request.operation;
    std::optional<Picture> first_frame;
    try {
      if (op == "list") {
        reply.value = catalog_.list(request.source, request.relative, request.text);
      } else if (op == "importFile" || op == "importFolder") {
        catalog_.import(request.text, op == "importFolder");
      } else if (op == "remove") {
        catalog_.remove(request.source, request.relative);
      } else {
        handle_playback(request, reply, first_frame);
      }
    } catch (const FlashCatalogError& error) {
      reply.code = error.code();
    } catch (const std::exception& error) {
      reply.code = op == "openFlash" || op == "flashState" ? kPlaybackError : kLocationError;
      reply.error = error.what();
    }
    if (reply.call || op == "closeFlash") {
      std::lock_guard lock(mutex_);
      if (first_frame) results_.frame = std::move(first_frame);
      results_.replies.push_back(std::move(reply));
    }
  }

  void handle_playback(const Request& request, Reply& reply,
                       [[maybe_unused]] std::optional<Picture>& first_frame) {
    const auto& op = request.operation;
#ifdef AETHER_FLUTTER_LINUX_FLASH
    if (op == "playbackAvailable") {
      reply.value = playback_.available();
    } else if (op == "openFlash") {
      playback_.reset_error();
      try {
        playback_.open(request);
        first_frame = playback_.publish_frame();
        if (!first_frame) throw std::runtime_error("Could not read the first Flash frame.");
        reply.value = playback_.state();
      } catch (...) {
        playback_.close();
        throw;
      }
    } else if (op == "closeFlash") {
      playback_.close();
      playback_.reset_error();
      std::lock_guard lock(mutex_);
      results_.frame.reset();
    } else if (op == "pauseFlash") {
      playback_.pause(request.flag);
      reply.value = playback_.state();
    } else if (op == "flashState") {
      reply.value = playback_.state();
    } else if (op == "flashForeground") {
      playback_.foreground(request.flag);
    } else if (op == "flashInput") {
      playback_.input(request);
    }
#else
    if (op == "playbackAvailable") reply.value = false;
    if (op == "openFlash") reply.code = kPlaybackError;
#endif
  }

#ifdef AETHER_FLUTTER_LINUX_FLASH
  bool publish() {
    auto frame = playback_.publish_frame();
    if (!frame) return false;
    std::lock_guard lock(mutex_);
    results_.frame = std::move(frame);
    return true;
  }
#endif

  FlashCatalog catalog_;
#ifdef AETHER_FLUTTER_LINUX_FLASH
  Playback playback_;
#endif
  std::mutex mutex_;
  std::condition_variable ready_;
  std::deque<Request> requests_;
  Results results_;
  bool stopping_ = false;
  std::thread thread_;
};

FlValue* field(FlValue* args, const char* name) {
  return args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
      ? fl_value_lookup_string(args, name) : nullptr;
}

std::string read_string(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
      ? fl_value_get_string(value) : "";
}

int64_t read_int(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_INT ? fl_value_get_int(value) : 0;
}

bool read_bool(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(value);
}

double read_coordinate(FlValue* value) {
  return value && fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT
      ? fl_value_get_float(value) : read_int(value);
}

Call hold(FlMethodCall* call) {
  return Call(FL_METHOD_CALL(g_object_ref(call)), g_object_unref);
}

class FlashLibrary {
 public:
  FlashLibrary(GtkWindow* window, FlEngine* engine)
      : window_(window),
        registrar_(FL_TEXTURE_REGISTRAR(g_object_ref(fl_engine_get_texture_registrar(engine)))),
        worker_(g_get_user_data_dir()) {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel_ = fl_method_channel_new(fl_engine_get_binary_messenger(engine),
                                     "aether/flash_library", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel_, +[](FlMethodChannel*, FlMethodCall* call,
                                                            gpointer data) {
      static_cast<FlashLibrary*>(data)->handle(call);
    }, this, nullptr);
  }

  ~FlashLibrary() {
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
    if (timer_) g_source_remove(timer_);
    if (chooser_) {
      gtk_native_dialog_destroy(GTK_NATIVE_DIALOG(chooser_));
      g_clear_object(&chooser_);
    }
    release_texture();
    release_linux_player(window_, this);
    g_object_unref(channel_);
    g_object_unref(registrar_);
  }

 private:
  void handle(FlMethodCall* call) {
    const std::string op = fl_method_call_get_name(call);
    auto* args = fl_method_call_get_args(call);
    Request request{};
    request.call = hold(call);
    request.operation = op;
    request.source = read_string(field(args, "source"));
    request.relative = read_string(field(args, "relative"));
    if (op == "importFile" || op == "importFolder") {
      choose(std::move(request));
      return;
    } else if (op == "list") {
      request.text = read_string(field(args, "query"));
    } else if (op == "openFlash") {
      if (opening_ || closing_ || !claim_linux_player(window_, this)) {
        fl_method_call_respond_error(call, kPlaybackError, "Flash playback is busy.", nullptr, nullptr);
        return;
      }
      // Restart replaces the session on its owner thread. Release the old
      // texture immediately and make Dart wait for the new first frame.
      release_texture();
      opening_ = true;
    } else if (op == "flashState" || op == "closeFlash" || op == "pauseFlash" ||
               op == "flashInput" || op == "flashForeground") {
      const auto id = read_int(op == "flashState" || op == "closeFlash"
                                   ? args : field(args, "textureId"));
      if (!texture_ || id != fl_texture_get_id(texture_)) {
        fl_method_call_respond_success(call, nullptr, nullptr);
        return;
      }
      if (op == "closeFlash") {
        closing_ = true;
        release_texture();
      }
      if (op == "pauseFlash" || op == "flashForeground") {
        request.flag = read_bool(field(args, op == "pauseFlash" ? "paused" : "active"));
      } else if (op == "flashInput") {
        request.x = read_coordinate(field(args, "x"));
        request.y = read_coordinate(field(args, "y"));
        request.kind = read_int(field(args, "kind"));
        request.code = read_int(field(args, "code"));
        request.unicode = read_int(field(args, "unicode"));
      }
    } else if (op != "remove" && op != "playbackAvailable") {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    enqueue(std::move(request));
  }

  void choose(Request request) {
    if (chooser_) {
      fl_method_call_respond_error(request.call.get(), "import_busy", nullptr, nullptr, nullptr);
      return;
    }
    const bool folder = request.operation == "importFolder";
    chooser_ = gtk_file_chooser_native_new(folder ? "Import Flash folder" : "Import Flash SWF",
        window_, folder ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER : GTK_FILE_CHOOSER_ACTION_OPEN,
        "_Import", "_Cancel");
    if (!folder) {
      auto* filter = gtk_file_filter_new();
      gtk_file_filter_set_name(filter, "Flash SWF");
      gtk_file_filter_add_pattern(filter, "*.[sS][wW][fF]");
      gtk_file_chooser_add_filter(GTK_FILE_CHOOSER(chooser_), filter);
    }
    chooser_request_ = std::move(request);
    g_signal_connect(chooser_, "response", G_CALLBACK(+[](GtkNativeDialog*, int response,
                                                          gpointer data) {
      static_cast<FlashLibrary*>(data)->chosen(response);
    }), this);
    gtk_native_dialog_show(GTK_NATIVE_DIALOG(chooser_));
  }

  void chosen(int response) {
    auto request = std::exchange(chooser_request_, {});
    g_autofree char* filename = response == GTK_RESPONSE_ACCEPT
        ? gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(chooser_)) : nullptr;
    gtk_native_dialog_destroy(GTK_NATIVE_DIALOG(chooser_));
    g_clear_object(&chooser_);
    if (filename) {
      request.text = filename;
      enqueue(std::move(request));
    } else if (response == GTK_RESPONSE_ACCEPT) {
      fl_method_call_respond_error(request.call.get(), kLocationError, nullptr, nullptr, nullptr);
    } else {
      fl_method_call_respond_success(request.call.get(), nullptr, nullptr);
    }
  }

  void enqueue(Request request) {
    if (request.call) ++pending_;
    worker_.post(std::move(request));
    if (!timer_) {
      timer_ = g_timeout_add(16, +[](gpointer data) -> gboolean {
        return static_cast<FlashLibrary*>(data)->collect();
      }, this);
    }
  }

  gboolean collect() {
    auto results = worker_.collect();
    for (auto& reply : results.replies) {
      if (reply.call) --pending_;
      if (reply.operation == "closeFlash") {
        closing_ = false;
        release_linux_player(window_, this);
      } else if (reply.operation == "openFlash") {
        opening_ = false;
        if (!reply.code) {
          texture_ = create_runtime_pixel_texture();
          if (!fl_texture_registrar_register_texture(registrar_, texture_)) {
            g_clear_object(&texture_);
            closing_ = true;
            Request close{};
            close.operation = "closeFlash";
            worker_.post(std::move(close));
            reply.code = kPlaybackError;
          }
        } else {
          release_linux_player(window_, this);
        }
      }
      if (!reply.call) continue;
      if (reply.code) {
        fl_method_call_respond_error(reply.call.get(), reply.code,
            reply.error.empty() ? nullptr : reply.error.c_str(), nullptr, nullptr);
      } else if (reply.value.is_null()) {
        fl_method_call_respond_success(reply.call.get(), nullptr, nullptr);
      } else if (reply.operation == "openFlash" || reply.operation == "flashState" ||
                 reply.operation == "pauseFlash") {
        // FlTexture IDs can exceed the integer range used by the JSON codec.
        // Use the method channel's native 64-bit integer for the texture ID.
        g_autoptr(FlValue) state = fl_value_new_map();
        if (texture_) {
          fl_value_set_string_take(state, "textureId", fl_value_new_int(fl_texture_get_id(texture_)));
        }
        fl_value_set_string_take(state, "width", fl_value_new_int(reply.value["width"].get<int64_t>()));
        fl_value_set_string_take(state, "height", fl_value_new_int(reply.value["height"].get<int64_t>()));
        fl_value_set_string_take(state, "paused", fl_value_new_bool(reply.value["paused"].get<bool>()));
        fl_method_call_respond_success(reply.call.get(), state, nullptr);
      } else {
        g_autoptr(FlJsonMessageCodec) codec = fl_json_message_codec_new();
        g_autoptr(FlValue) value = fl_json_message_codec_decode(codec, reply.value.dump().c_str(), nullptr);
        fl_method_call_respond_success(reply.call.get(), value, nullptr);
      }
    }
    if (texture_ && results.frame) {
      auto& frame = *results.frame;
      update_runtime_pixel_texture(texture_, frame.width, frame.height, std::move(frame.pixels));
      fl_texture_registrar_mark_texture_frame_available(registrar_, texture_);
    }
    if (pending_ || closing_ || texture_) return G_SOURCE_CONTINUE;
    timer_ = 0;
    return G_SOURCE_REMOVE;
  }

  void release_texture() {
    if (!texture_) return;
    fl_texture_registrar_unregister_texture(registrar_, texture_);
    g_clear_object(&texture_);
  }

  GtkWindow* window_;
  FlTextureRegistrar* registrar_;
  FlMethodChannel* channel_ = nullptr;
  GtkFileChooserNative* chooser_ = nullptr;
  Request chooser_request_;
  FlTexture* texture_ = nullptr;
  bool opening_ = false;
  bool closing_ = false;
  guint timer_ = 0;
  size_t pending_ = 0;
  Worker worker_;
};
}  // namespace

void register_flash_library(GtkWindow* window, FlEngine* engine) {
  g_signal_connect(window, "destroy", G_CALLBACK(+[](GtkWidget*, gpointer data) {
    delete static_cast<FlashLibrary*>(data);
  }), new FlashLibrary(window, engine));
}
