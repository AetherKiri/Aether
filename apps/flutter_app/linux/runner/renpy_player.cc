#include "renpy_player.h"

#include "aether/native_host/renpy_launch_linux.h"

#include <gdk/gdkx.h>
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <memory>
#include <nlohmann/json.hpp>
#include <string>
#include <utility>
#include <unistd.h>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;

struct Resources {
  fs::path bundle;
  fs::path data() const { return bundle / "data"; }
  fs::path sdk() const { return bundle / "renpy-runtime"; }
  fs::path player() const { return bundle / "lib/renpy/aether-renpy-linux"; }

  bool available(GtkWidget* window) const {
    auto* display = gtk_widget_get_display(window);
    if (bundle.empty() || !GDK_IS_X11_DISPLAY(display)) return false;
    int opcode = 0, event = 0, error = 0;
    if (!XQueryExtension(gdk_x11_display_get_xdisplay(display), "GLX", &opcode, &event, &error)) return false;
    const auto encodings = sdk() / "lib/python3.12/encodings";
    if (access((encodings / "__init__.pyc").c_str(), R_OK) != 0 &&
        access((encodings / "__init__.py").c_str(), R_OK) != 0) return false;
    for (const auto& file : {
             sdk() / "renpy.py", sdk() / "lib/py3-linux-x86_64/librenpython.so",
             sdk() / "lib/python3.12/site-packages/greenlet/__init__.py",
             data() / "aetherkiri-runtime-cjk.otf", data() / "renpy-host/embedded.py",
             data() / "renpy-host/host.py", data() / "renpy-host/overlay.rpy",
             player().parent_path() / "libaether_renpy_sdl_hook.so",
         }) {
      if (access(file.c_str(), R_OK) != 0) return false;
    }
    return access(player().c_str(), X_OK) == 0;
  }
};

FlValue* field(FlValue* args, const char* name) {
  return args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
             ? fl_value_lookup_string(args, name) : nullptr;
}

void reply(FlMethodCall* call, FlValue* value = nullptr) {
  fl_method_call_respond_success(call, value, nullptr);
}

void fail(FlMethodCall* call, const char* code) {
  fl_method_call_respond_error(call, code, nullptr, nullptr, nullptr);
}

class RenpyPlayer {
 public:
  RenpyPlayer(GtkOverlay* overlay, FlEngine* engine, Resources resources, bool available)
      : overlay_(GTK_OVERLAY(g_object_ref(overlay))), resources_(std::move(resources)), available_(available) {
    stage_ = gtk_drawing_area_new();
    gtk_widget_set_has_window(stage_, TRUE);
    gtk_widget_add_events(stage_, GDK_STRUCTURE_MASK);
    gtk_overlay_add_overlay(overlay_, stage_);
    g_object_ref(stage_);
    g_signal_connect(stage_, "map-event", G_CALLBACK(+[](GtkWidget*, GdkEvent*, gpointer data) {
      static_cast<RenpyPlayer*>(data)->focus_child();
      return FALSE;
    }), this);
    g_signal_connect(overlay_, "get-child-position", G_CALLBACK(position), this);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel_ = fl_method_channel_new(fl_engine_get_binary_messenger(engine),
                                     "aether/renpy_player", FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel_, handle_call, this, nullptr);
  }

  ~RenpyPlayer() {
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr, nullptr);
    if (preparation_) preparation_->owner = nullptr;
    if (completion_) completion_->owner = nullptr;
    stop_preparation_timer();
    if (exit_timer_) g_source_remove(exit_timer_);
    if (process_) g_subprocess_force_exit(process_);
    g_clear_object(&process_);
    g_clear_object(&close_call_);
    g_signal_handlers_disconnect_by_data(stage_, this);
    g_signal_handlers_disconnect_by_data(overlay_, this);
    g_object_unref(stage_);
    g_object_unref(overlay_);
    g_object_unref(channel_);
  }

 private:
  struct Completion { RenpyPlayer* owner; };
  struct Preparation {
    RenpyPlayer* owner;
    FlMethodCall* call;
    std::string game;
    fs::path user_data;
    Resources resources;
    aether::native_host::LinuxRenpyLaunch result;

    ~Preparation() { g_object_unref(call); }
  };

  static void handle_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
    try {
      static_cast<RenpyPlayer*>(data)->dispatch(call);
    } catch (const std::exception&) {
      fail(call, "session_unavailable");
    }
  }

  static gboolean position(GtkOverlay* overlay, GtkWidget* child, GtkAllocation* allocation, gpointer data) {
    const auto& self = *static_cast<RenpyPlayer*>(data);
    if (child != self.stage_) return FALSE;
    const auto width = std::max(1, gtk_widget_get_allocated_width(GTK_WIDGET(overlay)));
    const auto height = std::max(1, gtk_widget_get_allocated_height(GTK_WIDGET(overlay)));
    const auto x = std::clamp(self.bounds_.x, 0, width - 1);
    const auto y = std::clamp(self.bounds_.y, 0, height - 1);
    *allocation = {x, y, std::clamp(self.bounds_.width, 1, width - x),
                    std::clamp(self.bounds_.height, 1, height - y)};
    return TRUE;
  }

  bool bounds(FlValue* args) {
    if (!args || fl_value_get_type(args) != FL_VALUE_TYPE_LIST || fl_value_get_length(args) != 4) return false;
    int values[4];
    for (size_t index = 0; index < 4; ++index) {
      auto* value = fl_value_get_list_value(args, index);
      if (fl_value_get_type(value) != FL_VALUE_TYPE_FLOAT) return false;
      const double coordinate = fl_value_get_float(value);
      if (!std::isfinite(coordinate) || coordinate < 0 || coordinate > G_MAXINT) return false;
      values[index] = static_cast<int>(coordinate);
    }
    if (!values[2] || !values[3]) return false;
    bounds_ = {values[0], values[1], values[2], values[3]};
    gtk_widget_queue_resize(GTK_WIDGET(overlay_));
    return true;
  }

  void dispatch(FlMethodCall* call) {
    const std::string method = fl_method_call_get_name(call);
    auto* args = fl_method_call_get_args(call);
    if (method == "available") {
      g_autoptr(FlValue) value = fl_value_new_bool(available_);
      reply(call, value);
    } else if (method == "open") {
      open(call, args);
    } else if (method == "state") {
      read_state();
      g_autoptr(FlValue) value = fl_value_new_map();
      fl_value_set_string_take(value, "phase", fl_value_new_string(phase_.c_str()));
      if (!error_.empty()) fl_value_set_string_take(value, "error", fl_value_new_string(error_.c_str()));
      reply(call, value);
    } else if (method == "setBounds") {
      if (bounds(args)) reply(call);
      else fail(call, "invalid_project");
    } else if (method == "setPaused") {
      const bool paused = args && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL && fl_value_get_bool(args);
      if (paused_ != paused) {
        paused_ = paused;
        if (phase_ == "ready") set_pause();
      }
      reply(call);
    } else if (method == "close") {
      close(call);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
    }
  }

  void open(FlMethodCall* call, FlValue* args) {
    if (!available_) { fail(call, "player_unavailable"); return; }
    if (process_ || preparation_) { fail(call, "session_unavailable"); return; }
    auto* game = field(args, "path");
    if (!game || fl_value_get_type(game) != FL_VALUE_TYPE_STRING || !bounds(field(args, "bounds"))) {
      fail(call, "invalid_project");
      return;
    }

    phase_ = "preparing";
    error_.clear();
    preparation_ = new Preparation{
        this, FL_METHOD_CALL(g_object_ref(call)), fl_value_get_string(game),
        fs::u8path(g_get_user_data_dir()), resources_, {}};
    g_autoptr(GTask) task = g_task_new(nullptr, nullptr, +[](GObject*, GAsyncResult* result, gpointer) {
      auto& work = *static_cast<Preparation*>(g_task_get_task_data(G_TASK(result)));
      if (work.owner) {
        work.owner->preparation_ = nullptr;
        try {
          work.owner->start_process(work.call, work.result);
        } catch (const std::exception&) {
          fail(work.call, "session_unavailable");
        }
      } else if (!work.result.manifest.empty()) {
        // A closed player can leave an already started bank migration to
        // finish, but its result must not open another game process.
        std::error_code ignored;
        fs::remove_all(work.result.manifest.parent_path(), ignored);
      }
    }, nullptr);
    g_task_set_task_data(task, preparation_, +[](gpointer data) { delete static_cast<Preparation*>(data); });
    g_task_run_in_thread(task, +[](GTask* task, gpointer, gpointer data, GCancellable*) {
      auto& work = *static_cast<Preparation*>(data);
      try {
        work.result = aether::native_host::PrepareLinuxRenpyLaunch(
            work.game.c_str(), work.user_data / "aether-flutter",
            work.user_data / "godot/app_userdata/AetherKiri", work.resources.sdk(), work.resources.data());
      } catch (const std::exception&) {
        work.result.error = "session_unavailable";
      }
      g_task_return_boolean(task, true);
    });
  }

  void start_process(FlMethodCall* call, const aether::native_host::LinuxRenpyLaunch& launch) {
    if (!launch.error.empty()) { fail(call, launch.error.c_str()); return; }
    gtk_widget_realize(stage_);
    auto* surface = gtk_widget_get_window(stage_);
    if (!surface || !GDK_IS_X11_WINDOW(surface)) { fail(call, "player_unavailable"); return; }
    // Size the unmapped viewport before the SDL renderer attaches from its
    // own X11 connection. GTK positions it when the first frame is ready.
    GtkAllocation initial;
    position(overlay_, stage_, &initial, this);
    gdk_window_resize(surface, initial.width, initial.height);
    gdk_display_sync(gdk_window_get_display(surface));
    const auto xid = std::to_string(gdk_x11_window_get_xid(surface));
    const auto player = resources_.player();
    const auto sdk = resources_.sdk();
    const char* command[] = {player.c_str(), xid.c_str(), sdk.c_str(), launch.manifest.c_str(), nullptr};
    g_autoptr(GError) error = nullptr;
    process_ = g_subprocess_newv(command, G_SUBPROCESS_FLAGS_STDIN_PIPE, &error);
    if (!process_) {
      g_warning("Could not start the Ren'Py process: %s", error->message);
      fail(call, "session_unavailable");
      return;
    }
    manifest_ = launch.manifest;
    phase_ = "preparing";
    error_.clear();
    paused_ = false;
    // The child sets up Python and the project before it creates an SDL window.
    // Dart applies the renderer's startup timeout after the window attaches.
    preparation_timer_ = g_timeout_add_seconds(120, +[](gpointer data) {
      auto& self = *static_cast<RenpyPlayer*>(data);
      self.preparation_timer_ = 0;
      self.phase_ = "error";
      self.error_ = "startup_timeout";
      g_subprocess_force_exit(self.process_);
      return G_SOURCE_REMOVE;
    }, this);
    completion_ = new Completion{this};
    g_subprocess_wait_async(process_, nullptr, +[](GObject* source, GAsyncResult* result, gpointer data) {
      std::unique_ptr<Completion> completion(static_cast<Completion*>(data));
      auto* child = G_SUBPROCESS(source);
      const bool ok = g_subprocess_wait_finish(child, result, nullptr) && g_subprocess_get_successful(child);
      if (completion->owner) completion->owner->finished(ok);
    }, completion_);
    reply(call);
  }

  void read_state(bool allow_attach = true) {
    if (!process_ || close_call_ || phase_ == "closed" || phase_ == "error") return;
    std::ifstream input(manifest_.parent_path() / "state.json");
    if (!input) return;
    const auto state = json::parse(input, nullptr, false);
    if (!state.is_object() || !state.contains("phase") || !state["phase"].is_string()) return;
    const auto phase = state["phase"].get<std::string>();
    if (phase == "ready" && phase_ != "ready" && allow_attach) {
      stop_preparation_timer();
      phase_ = child_window() ? "ready" : "error";
      if (phase_ == "ready") set_pause();
      else error_ = "session_unavailable";
    } else if (phase == "error") {
      stop_preparation_timer();
      phase_ = "error";
      error_ = state.contains("error") && state["error"].is_string()
                   ? state["error"].get<std::string>() : "session_unavailable";
      gtk_widget_hide(stage_);
    } else if (phase == "exited") {
      stop_preparation_timer();
      phase_ = "closed";
      gtk_widget_hide(stage_);
    } else if (phase_ == "preparing" && allow_attach && child_window()) {
      stop_preparation_timer();
      phase_ = "loading";
    }
  }

  void stop_preparation_timer() {
    if (!preparation_timer_) return;
    g_source_remove(preparation_timer_);
    preparation_timer_ = 0;
  }

  Window child_window() const {
    auto* surface = gtk_widget_get_window(stage_);
    if (!surface) return None;
    auto* gdk = gdk_window_get_display(surface);
    auto* display = gdk_x11_display_get_xdisplay(gdk);
    Window root = None, parent = None, child = None, *children = nullptr;
    unsigned int count = 0;
    gdk_x11_display_error_trap_push(gdk);
    if (XQueryTree(display, gdk_x11_window_get_xid(surface), &root, &parent, &children, &count) && count) {
      child = children[count - 1];
    }
    if (children) XFree(children);
    gdk_x11_display_error_trap_pop_ignored(gdk);
    return child;
  }

  void set_pause() {
    if (!process_ || close_call_) return;
    const char command = paused_ ? 'p' : 'r';
    g_output_stream_write(g_subprocess_get_stdin_pipe(process_), &command, 1, nullptr, nullptr);
    gtk_widget_set_visible(stage_, !paused_);
  }

  void focus_child() const {
    if (phase_ != "ready" || paused_ || close_call_) return;
    auto* root = gtk_widget_get_toplevel(stage_);
    if (!GTK_IS_WINDOW(root) || !gtk_window_is_active(GTK_WINDOW(root))) return;
    const auto child = child_window();
    if (!child) return;
    auto* surface = gtk_widget_get_window(stage_);
    auto* gdk = gdk_window_get_display(surface);
    auto* display = gdk_x11_display_get_xdisplay(gdk);
    gdk_x11_display_error_trap_push(gdk);
    XSetInputFocus(display, child, RevertToParent, CurrentTime);
    gdk_x11_display_error_trap_pop_ignored(gdk);
  }

  void close(FlMethodCall* call) {
    if (preparation_) {
      preparation_->owner = nullptr;
      reply(preparation_->call);
      preparation_ = nullptr;
      phase_ = "closed";
    }
    if (!process_ || close_call_) { reply(call); return; }
    stop_preparation_timer();
    gtk_widget_hide(stage_);
    close_call_ = FL_METHOD_CALL(g_object_ref(call));
    g_output_stream_close(g_subprocess_get_stdin_pipe(process_), nullptr, nullptr);
    exit_timer_ = g_timeout_add_seconds(4, +[](gpointer data) {
      auto& self = *static_cast<RenpyPlayer*>(data);
      self.exit_timer_ = 0;
      g_subprocess_force_exit(self.process_);
      return G_SOURCE_REMOVE;
    }, this);
  }

  void finished(bool ok) {
    completion_ = nullptr;
    stop_preparation_timer();
    if (exit_timer_) { g_source_remove(exit_timer_); exit_timer_ = 0; }
    read_state(false);
    gtk_widget_hide(stage_);
    if (close_call_ || (ok && phase_ != "error")) {
      phase_ = "closed";
    } else if (phase_ != "error") {
      phase_ = "error";
      error_ = "session_unavailable";
    }
    std::error_code ignored;
    const auto session = manifest_.parent_path();
    fs::remove_all(ok && phase_ == "closed" ? session : session / "project", ignored);
    g_clear_object(&process_);
    if (close_call_) {
      reply(close_call_);
      g_clear_object(&close_call_);
    }
  }

  GtkOverlay* overlay_;
  Resources resources_;
  bool available_;
  GtkWidget* stage_ = nullptr;
  FlMethodChannel* channel_ = nullptr;
  GtkAllocation bounds_{0, 0, 1, 1};
  Preparation* preparation_ = nullptr;
  GSubprocess* process_ = nullptr;
  Completion* completion_ = nullptr;
  FlMethodCall* close_call_ = nullptr;
  guint preparation_timer_ = 0;
  guint exit_timer_ = 0;
  fs::path manifest_;
  std::string phase_ = "closed";
  std::string error_;
  bool paused_ = false;
};
}  // namespace

bool register_renpy_player(GtkWindow* window, GtkOverlay* overlay, FlEngine* engine) {
  g_autofree char* executable = g_file_read_link("/proc/self/exe", nullptr);
  Resources resources{executable ? fs::u8path(executable).parent_path() : fs::path{}};
  const auto available = resources.available(GTK_WIDGET(window));
  auto* player = new RenpyPlayer(overlay, engine, std::move(resources), available);
  g_signal_connect(window, "destroy", G_CALLBACK(+[](GtkWidget*, gpointer data) {
    delete static_cast<RenpyPlayer*>(data);
  }), player);
  return available;
}
