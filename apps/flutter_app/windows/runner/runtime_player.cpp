#include "runtime_player.h"

#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_playback.h"

#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <mutex>
#include <new>
#include <stdexcept>
#include <string>
#include <system_error>
#include <vector>

namespace {

namespace fs = std::filesystem;
namespace routing = aether::native_host;
using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using MethodCall = flutter::MethodCall<EncodableValue>;
using MethodResult = flutter::MethodResult<EncodableValue>;

constexpr UINT_PTR kPlaybackTimer = 1;

const EncodableValue* Field(const EncodableValue* args, const char* key) {
  const auto* map = std::get_if<EncodableMap>(args);
  if (!map) return nullptr;
  const auto found = map->find(EncodableValue(key));
  return found == map->end() ? nullptr : &found->second;
}

std::string String(const EncodableValue* value) {
  const auto* text = std::get_if<std::string>(value);
  return text ? *text : std::string{};
}

int64_t Integer(const EncodableValue* value) {
  if (const auto* narrow = std::get_if<int32_t>(value)) return *narrow;
  if (const auto* wide = std::get_if<int64_t>(value)) return *wide;
  return 0;
}

double Number(const EncodableValue* value) {
  const auto* number = std::get_if<double>(value);
  return number ? *number : static_cast<double>(Integer(value));
}

bool Boolean(const EncodableValue* value) {
  const auto* enabled = std::get_if<bool>(value);
  return enabled && *enabled;
}

EncodableList Strings(const std::vector<std::string>& strings) {
  return EncodableList(strings.begin(), strings.end());
}

void CheckResult(HRESULT result, const char* message) {
  if (FAILED(result)) {
    throw std::system_error(result, std::system_category(), message);
  }
}

void CheckWin32(BOOL result, const char* message) {
  if (!result) {
    throw std::system_error(static_cast<int>(GetLastError()),
                            std::system_category(), message);
  }
}

fs::path AppStorage() {
  PWSTR known_folder = nullptr;
  const auto result = SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr,
                                           &known_folder);
  std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> folder(known_folder,
                                                           CoTaskMemFree);
  CheckResult(result, "Could not find local app storage");
  return fs::path(folder.get()) / L"Aether" / L"Flutter";
}

fs::path BundleFont() {
  std::wstring executable(32768, L'\0');
  const DWORD length = GetModuleFileNameW(nullptr, executable.data(),
                                          static_cast<DWORD>(executable.size()));
  CheckWin32(length > 0 && length < executable.size(),
             "Could not find the Aether executable");
  executable.resize(length);
  return fs::path(executable).parent_path() / L"data" /
         L"aetherkiri-runtime-cjk.otf";
}

std::string PickPath(HWND window, bool folder, const std::string& initial) {
  using Microsoft::WRL::ComPtr;
  ComPtr<IFileOpenDialog> dialog;
  CheckResult(CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                               CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog)),
              "Could not open a file dialog");
  FILEOPENDIALOGOPTIONS options = 0;
  CheckResult(dialog->GetOptions(&options), "Could not read file dialog options");
  options |= FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_NOCHANGEDIR;
  options |= folder ? FOS_PICKFOLDERS : FOS_FILEMUSTEXIST;
  CheckResult(dialog->SetOptions(options), "Could not set file dialog options");
  if (!folder) {
    const COMDLG_FILTERSPEC filters[] = {
        {L"Game launch files", L"*.exe;*.xp3;*.hcb"},
        {L"All files", L"*.*"},
    };
    CheckResult(dialog->SetFileTypes(ARRAYSIZE(filters), filters),
                "Could not set launch file filters");
  }
  if (!initial.empty()) {
    ComPtr<IShellItem> directory;
    if (SUCCEEDED(SHCreateItemFromParsingName(fs::u8path(initial).c_str(),
                                              nullptr, IID_PPV_ARGS(&directory)))) {
      dialog->SetFolder(directory.Get());
    }
  }
  const auto shown = dialog->Show(window);
  if (shown == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return {};
  CheckResult(shown, "Could not show the file dialog");
  ComPtr<IShellItem> item;
  CheckResult(dialog->GetResult(&item), "Could not read the selected path");
  PWSTR selected_path = nullptr;
  const auto name = item->GetDisplayName(SIGDN_FILESYSPATH, &selected_path);
  std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> path(selected_path,
                                                         CoTaskMemFree);
  CheckResult(name, "Could not resolve the selected path");
  return fs::path(path.get()).u8string();
}

class RuntimeTexture {
 public:
  RuntimeTexture() : texture_(flutter::PixelBufferTexture(
      [this](size_t, size_t) { return CopyBuffer(); })) {}

  flutter::TextureVariant* texture() { return &texture_; }

  void Publish(const uint8_t* bytes, const engine_frame_desc_t& frame) {
    const size_t row_bytes = static_cast<size_t>(frame.width) * 4;
    auto pixels = std::make_shared<Frame>();
    pixels->bytes.resize(row_bytes * frame.height);
    pixels->width = frame.width;
    pixels->height = frame.height;
    for (size_t row = 0; row < frame.height; ++row) {
      std::memcpy(pixels->bytes.data() + row * row_bytes,
                  bytes + row * frame.stride_bytes, row_bytes);
    }
    std::lock_guard lock(mutex_);
    frame_ = std::move(pixels);
  }

 private:
  struct Frame {
    std::vector<uint8_t> bytes;
    size_t width;
    size_t height;
  };

  struct Lease {
    std::shared_ptr<const Frame> frame;
    FlutterDesktopPixelBuffer buffer;
  };

  const FlutterDesktopPixelBuffer* CopyBuffer() {
    std::lock_guard lock(mutex_);
    if (!frame_) return nullptr;
    // Flutter releases each buffer after uploading it on its render thread.
    auto* lease = new (std::nothrow) Lease{frame_, {}};
    if (!lease) return nullptr;
    lease->buffer.buffer = lease->frame->bytes.data();
    lease->buffer.width = lease->frame->width;
    lease->buffer.height = lease->frame->height;
    lease->buffer.release_callback = [](void* context) {
      delete static_cast<Lease*>(context);
    };
    lease->buffer.release_context = lease;
    return &lease->buffer;
  }

  std::mutex mutex_;
  std::shared_ptr<const Frame> frame_;
  flutter::TextureVariant texture_;
};

std::vector<std::string> Providers() {
  std::vector<std::string> providers;
  const size_t count = aether_runtime_playback_provider_count();
  providers.reserve(count);
  for (size_t index = 0; index < count; ++index) {
    providers.emplace_back(aether_runtime_playback_provider_at(index));
  }
  return providers;
}

void Inspect(const MethodCall& call, MethodResult& result,
             const std::string& path) {
  const auto& files = aether::game_detection::DiskFiles();
  if (call.method_name() == "validateLaunchFile") {
    auto selected = String(Field(call.arguments(), "selectedPath"));
    const auto suggestion = String(Field(call.arguments(), "suggestion"));
    if (!suggestion.empty()) {
      selected = (fs::u8path(path) / fs::u8path(suggestion)).u8string();
    }
    const auto validated = routing::ValidateGameLaunchFile(files, path, selected);
    result.Success(EncodableMap{
        {"reason", routing::LaunchReasonName(validated.reason)},
        {"launchFile", validated.relative},
    });
    return;
  }
  // Register the linked providers before reading the dispatch registry.
  const auto sessions = Providers();
  const routing::LaunchCapabilities capabilities{
      routing::RegisteredLaunchProviders(), sessions, {}, true};
  const routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
  if (call.method_name() == "launchFileOptions") {
    const auto options = routing::GameLaunchFileOptions(environment, path);
    result.Success(EncodableMap{
        {"canSelect", options.can_select},
        {"suggestions", Strings(options.suggestions)},
    });
    return;
  }
  const auto info = routing::InspectGameImport(environment, path);
  if (!info) {
    result.Success();
    return;
  }
  EncodableMap data{
      {"title", info->title.empty() ? "Game" : info->title},
      {"runtime", info->metadata.engine},
      {"metadataSignals", Strings(info->metadata.signals)},
      {"canPlay", info->route.host == routing::LaunchHost::Native},
      {"routeReason", routing::LaunchReasonName(info->route.reason)},
  };
  if (!info->launch_file.empty()) data.emplace("launchFile", info->launch_file);
  result.Success(data);
}

}  // namespace

class RuntimePlayer::Impl {
 public:
  Impl(HWND window, flutter::FlutterEngine& engine)
      : window_(window),
        registrar_(flutter::PluginRegistrarManager::GetInstance()
                       ->GetRegistrar<flutter::PluginRegistrarWindows>(
                           engine.GetRegistrarForPlugin("aether_runtime_player"))
                       ->texture_registrar()),
        channel_(engine.messenger(), "aether/runtime_player",
                 &flutter::StandardMethodCodec::GetInstance()) {
    channel_.SetMethodCallHandler(
        [this](const MethodCall& call, std::unique_ptr<MethodResult> result) {
          try {
            Dispatch(call, *result);
          } catch (const std::exception& error) {
            result->Error("runtime_player", error.what());
          }
        });
  }

  ~Impl() {
    channel_.SetMethodCallHandler(nullptr);
    Close();
  }

  bool HandleTimer(WPARAM timer_id) {
    if (timer_id != kPlaybackTimer) return false;
    if (!texture_) return true;
    try {
      switch (aether_runtime_playback_tick(player_.get())) {
        case AETHER_RUNTIME_PLAYING:
          PublishFrame();
          if (platform_ready_) DispatchPlatformRequest();
          break;
        case AETHER_RUNTIME_FAILED:
          End(std::make_unique<EncodableValue>(PlayerError()));
          break;
        case AETHER_RUNTIME_FINISHED:
          End(nullptr);
          break;
        default:
          break;
      }
    } catch (const std::exception& error) {
      End(std::make_unique<EncodableValue>(error.what()));
    }
    return true;
  }

 private:
  void Dispatch(const MethodCall& call, MethodResult& result) {
    const auto& method = call.method_name();
    const auto* args = call.arguments();
    const auto path = String(Field(args, "path"));
    if (method == "loadShell" || method == "saveShell") {
      ShellStorage(result, method == "saveShell", args);
    } else if (method == "chooseFolder" || method == "chooseLaunchFile") {
      if (choosing_path_) {
        result.Error("picker_busy", "A file chooser is already open.");
        return;
      }
      struct PickerGuard {
        bool& active;
        ~PickerGuard() { active = false; }
      } guard{choosing_path_};
      choosing_path_ = true;
      const bool folder = method == "chooseFolder";
      const auto selected = PickPath(window_, folder, path);
      if (selected.empty()) {
        result.Success();
      } else if (folder) {
        result.Success(EncodableMap{{"path", selected}});
      } else {
        result.Success(EncodableValue(selected));
      }
    } else if (method == "inspect" || method == "launchFileOptions" ||
               method == "validateLaunchFile") {
      Inspect(call, result, path);
    } else if (method == "nativeSessions") {
      result.Success(Strings(Providers()));
    } else if (method == "open") {
      try {
        Open(result, path, String(Field(args, "launchFile")));
      } catch (...) {
        Close();
        throw;
      }
    } else if (method == "close") {
      Close();
      result.Success();
    } else if (method == "runtimePlatformReady") {
      if (expects_platform_ready_ && Integer(args) == session_) {
        platform_ready_ = true;
      }
      result.Success();
    } else if (method == "setPaused") {
      if (texture_ &&
          !aether_runtime_playback_set_paused(player_.get(), Boolean(args))) {
        result.Error("runtime_player", PlayerError());
      } else {
        result.Success();
      }
    } else if (method == "input") {
      Input(args);
      result.Success();
    } else {
      result.NotImplemented();
    }
  }

  void ShellStorage(MethodResult& result, bool save, const EncodableValue* args) {
    const auto path = AppStorage() / L"shell.json";
    if (!save) {
      if (fs::exists(path)) {
        std::ifstream file(path, std::ios::binary);
        if (!file) throw std::runtime_error("Could not open shell settings.");
        std::string data(std::istreambuf_iterator<char>(file), {});
        if (file.bad()) throw std::runtime_error("Could not read shell settings.");
        result.Success(EncodableValue(std::move(data)));
      } else {
        result.Success();
      }
      return;
    }
    const auto* json = std::get_if<std::string>(args);
    if (!json) {
      result.Error("invalid_argument", "Shell settings must be a JSON string.");
      return;
    }
    fs::create_directories(path.parent_path());
    auto temporary = path;
    temporary += L"." + std::to_wstring(GetCurrentProcessId()) + L".tmp";
    try {
      std::ofstream file(temporary, std::ios::binary | std::ios::trunc);
      file.exceptions(std::ios::failbit | std::ios::badbit);
      file.write(json->data(), static_cast<std::streamsize>(json->size()));
      file.close();
      CheckWin32(MoveFileExW(temporary.c_str(), path.c_str(),
                             MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH),
                 "Could not replace shell settings");
    } catch (...) {
      std::error_code ignored;
      fs::remove(temporary, ignored);
      throw;
    }
    result.Success();
  }

  std::string PlayerError() const {
    const char* detail = aether_runtime_playback_error(player_.get());
    return detail && *detail ? detail : "Could not play the game.";
  }

  void Open(MethodResult& result, const std::string& path,
            const std::string& launch_file) {
    Close();
    if (!player_) player_.reset(aether_runtime_playback_create());
    if (!player_) {
      result.Error("runtime_player", "Could not create the playback session.");
      return;
    }
    const auto storage = AppStorage().u8string();
    const auto font = BundleFont().u8string();
    const bool opened = aether_runtime_playback_open(
        player_.get(), path.c_str(), launch_file.c_str(), storage.c_str(),
        font.c_str());
    EncodableValue route;
    aether_runtime_launch_info info{};
    if (aether_runtime_playback_launch_info(player_.get(), &info)) {
      route = EncodableMap{{"runtime", info.runtime}, {"host", info.host},
                           {"reason", info.reason}};
      expects_platform_ready_ =
          info.runtime && std::strcmp(info.runtime, "xsystem35") == 0;
    }
    if (!opened) {
      const auto error = PlayerError();
      Close();
      result.Error("runtime_player", error, route);
      return;
    }
    texture_ = std::make_shared<RuntimeTexture>();
    texture_id_ = registrar_->RegisterTexture(texture_->texture());
    if (texture_id_ <= 0 || !SetTimer(window_, kPlaybackTimer, 16, nullptr)) {
      Close();
      result.Error("runtime_player", "Could not start the playback texture.",
                   route);
      return;
    }
    prompt_session_ = std::make_shared<int>(0);
    EncodableMap opened_session{
        {"textureId", texture_id_},
        {"session", ++session_},
        {"route", route},
    };
    if (expects_platform_ready_) {
      opened_session.emplace("requiresPlatformReady", true);
    }
    result.Success(opened_session);
  }

  void Close() {
    KillTimer(window_, kPlaybackTimer);
    prompt_session_.reset();
    expects_platform_ready_ = platform_ready_ = false;
    if (player_) aether_runtime_playback_close(player_.get());
    if (texture_id_ > 0) {
      registrar_->UnregisterTexture(
          texture_id_, [texture = std::move(texture_)] {});
    }
    texture_.reset();
    texture_id_ = -1;
    last_frame_ = {};
  }

  void End(std::unique_ptr<EncodableValue> error) {
    Close();
    channel_.InvokeMethod("ended", std::move(error));
  }

  void DispatchPlatformRequest() {
    aether_runtime_platform_request request{};
    if (!aether_runtime_playback_poll_platform_request(player_.get(), &request) ||
        std::strcmp(request.operation, "xsystem35_dialog") != 0) {
      return;
    }
    const auto send = [session = std::weak_ptr<int>(prompt_session_),
                       player = player_.get()](const EncodableValue* value) {
      if (!session.lock()) return;
      const auto* response = value ? std::get_if<std::string>(value) : nullptr;
      aether_runtime_playback_submit_platform_response(
          player, "xsystem35_dialog", response ? response->c_str() : "result=0&text=");
    };
    auto reply = std::make_unique<flutter::MethodResultFunctions<EncodableValue>>(
        send,
        [send](const std::string&, const std::string&, const EncodableValue*) {
          send(nullptr);
        },
        [send]() { send(nullptr); });
    channel_.InvokeMethod("runtimePlatformDialog", std::make_unique<EncodableValue>(
        EncodableMap{{"session", session_}, {"argument", request.argument}}),
        std::move(reply));
  }

  void PublishFrame() {
    engine_frame_desc_t frame{};
    const auto* serial = last_frame_.width ? &last_frame_.frame_serial : nullptr;
    const auto* bytes = aether_runtime_playback_read_frame(player_.get(), serial,
                                                           &frame);
    const size_t row_bytes = static_cast<size_t>(frame.width) * 4;
    if (!bytes || !row_bytes || !frame.height || frame.stride_bytes < row_bytes ||
        frame.height > std::numeric_limits<size_t>::max() / row_bytes) {
      return;
    }
    texture_->Publish(bytes, frame);
    registrar_->MarkTextureFrameAvailable(texture_id_);
    if (last_frame_.width != frame.width || last_frame_.height != frame.height) {
      channel_.InvokeMethod("frameSize", std::make_unique<EncodableValue>(
          EncodableMap{{"width", static_cast<int64_t>(frame.width)},
                       {"height", static_cast<int64_t>(frame.height)}}));
    }
    last_frame_ = frame;
  }

  void Input(const EncodableValue* args) {
    if (!texture_) return;
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = static_cast<uint32_t>(Integer(Field(args, "type")));
    event.key_code = static_cast<int32_t>(Integer(Field(args, "key")));
    event.unicode_codepoint = static_cast<uint32_t>(Integer(Field(args, "unicode")));
    event.x = Number(Field(args, "x"));
    event.y = Number(Field(args, "y"));
    event.delta_y = Number(Field(args, "scroll"));
    event.button = static_cast<int32_t>(Integer(Field(args, "button")));
    event.pointer_id = static_cast<int32_t>(Integer(Field(args, "pointer")));
    event.modifiers = static_cast<int32_t>(Integer(Field(args, "modifiers")));
    if (Boolean(Field(args, "cancelled"))) {
      event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    }
    aether_runtime_playback_input(player_.get(), &event);
  }

  HWND const window_;
  flutter::TextureRegistrar* const registrar_;
  flutter::MethodChannel<EncodableValue> channel_;
  std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
      player_{nullptr, aether_runtime_playback_destroy};
  std::shared_ptr<RuntimeTexture> texture_;
  std::shared_ptr<int> prompt_session_;
  int64_t texture_id_ = -1;
  int64_t session_ = 0;
  bool choosing_path_ = false;
  bool expects_platform_ready_ = false;
  bool platform_ready_ = false;
  engine_frame_desc_t last_frame_{};
};

RuntimePlayer::RuntimePlayer(HWND window, flutter::FlutterEngine& engine)
    : impl_(std::make_unique<Impl>(window, engine)) {}

RuntimePlayer::~RuntimePlayer() = default;

bool RuntimePlayer::HandleTimer(WPARAM timer_id) {
  return impl_->HandleTimer(timer_id);
}
