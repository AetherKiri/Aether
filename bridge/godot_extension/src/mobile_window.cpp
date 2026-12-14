#include "mobile_window.h"
#include <cstdlib>
#include <godot_cpp/classes/display_server.hpp>
#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/window.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/color.hpp>
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#ifdef __ANDROID__
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/java_class.hpp>
#include <godot_cpp/classes/java_class_wrapper.hpp>
#endif

namespace godot {
class AetherMobileWindow : public Node {
    GDCLASS(AetherMobileWindow, Node)
    void *handle_ = nullptr;
#ifdef __ANDROID__
    static Ref<JavaClass> bridge() {
        if (!JavaClassWrapper::get_singleton() ||
            !Engine::get_singleton()->has_singleton("AndroidRuntime")) return {};
        return JavaClassWrapper::get_singleton()->wrap("org.aether.mobile.MobileWindow");
    }
    static Variant activity() {
        return Engine::get_singleton()->get_singleton("AndroidRuntime")->call("getActivity");
    }
#endif
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("configure", "game_active", "pip_enabled", "player", "shell_background"), &AetherMobileWindow::configure, DEFVAL(Variant()), DEFVAL(Color(1, 1, 1)));
        ClassDB::bind_method(D_METHOD("handles_game_lifecycle"), &AetherMobileWindow::handles_game_lifecycle);
        ClassDB::bind_method(D_METHOD("is_ipad"), &AetherMobileWindow::is_ipad);
        ClassDB::bind_method(D_METHOD("is_supported"), &AetherMobileWindow::is_supported);
        ClassDB::bind_method(D_METHOD("is_in_picture_in_picture"), &AetherMobileWindow::is_in_picture_in_picture);
        ClassDB::bind_method(D_METHOD("take_import_event"), &AetherMobileWindow::take_import_event);
        ClassDB::bind_method(D_METHOD("consume_pending_imports"), &AetherMobileWindow::consume_pending_imports);
    }
public:
    String take_import_event() {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        char *json = aether_ios_import_take_event();
        String result = json ? String::utf8(json) : String();
        std::free(json);
        return result;
#else
        return {};
#endif
    }
    void consume_pending_imports() {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        aether_ios_import_consume_pending();
#endif
    }
    ~AetherMobileWindow() override {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        if (handle_) aether_mobile_window_close(handle_);
#endif
    }
    void configure(bool game_active, bool pip_enabled, Object* player, const Color& shell_background) {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        // Godot re-copies its controller methods onto the SwiftUI root in
        // viewDidAppear. Those methods read these live settings, so they must
        // agree with our UIKit host even before its next appearance update.
        ProjectSettings::get_singleton()->set_setting("display/window/ios/hide_status_bar", game_active);
        ProjectSettings::get_singleton()->set_setting("display/window/ios/hide_home_indicator", game_active);
        if (!handle_ && get_window()) {
            handle_ = aether_mobile_window_open(DisplayServer::get_singleton()->window_get_native_handle(
                DisplayServer::WINDOW_VIEW, get_window()->get_window_id()));
        }
        if (handle_) {
            aether_mobile_window_set_engine(handle_, MobileWindowEngine(player));
            aether_mobile_window_configure(handle_, game_active, pip_enabled, shell_background.srgb_to_linear().get_luminance() < 0.5f);
        }
#elif defined(__ANDROID__)
        Ref<JavaClass> api = bridge();
        if (api.is_valid()) api->call("configure", activity(), game_active, pip_enabled,
            String("#") + (game_active ? Color(0, 0, 0) : shell_background).to_html(false));
#endif
    }
    bool handles_game_lifecycle() const {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        return handle_ && aether_mobile_window_handles_lifecycle(handle_);
#else
        return false;
#endif
    }
    bool is_ipad() const {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        return aether_mobile_window_is_ipad();
#else
        return false;
#endif
    }
    bool is_supported() const {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        return handle_ && aether_mobile_window_supported(handle_);
#elif defined(__ANDROID__)
        Ref<JavaClass> api = bridge();
        return api.is_valid() && bool(api->call("isSupported", activity()));
#else
        return false;
#endif
    }
    bool is_in_picture_in_picture() const {
#if defined(__APPLE__) && TARGET_OS_IPHONE
        return handle_ && aether_mobile_window_in_pip(handle_);
#elif defined(__ANDROID__)
        Ref<JavaClass> api = bridge();
        return api.is_valid() && bool(api->call("isInPictureInPicture", activity()));
#else
        return false;
#endif
    }
};
void RegisterAetherMobileWindow() { ClassDB::register_class<AetherMobileWindow>(); }
}
