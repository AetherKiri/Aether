#include "webdav_client.h"
#include "webdav_config.h"

#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>

namespace godot {

// Resolve system credentials on the main thread. The worker owns this request
// and never touches the player node or passes a stored password to GDScript.
class AetherWebDAVRequest : public RefCounted {
    GDCLASS(AetherWebDAVRequest, RefCounted)
    Dictionary settings;
    std::atomic_bool cancelled{false};

protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("configure", "config"), &AetherWebDAVRequest::configure);
        ClassDB::bind_method(D_METHOD("cancel"), &AetherWebDAVRequest::cancel);
        ClassDB::bind_method(D_METHOD("transfer", "action", "key", "path"), &AetherWebDAVRequest::transfer);
    }

public:
    bool configure(const Dictionary &config) {
        settings = resolve_webdav_config(config);
        return !settings.is_empty();
    }

    void cancel() { cancelled = true; }

    String transfer(const String &action, const String &key, const String &path) const {
        if (settings.is_empty()) return "webdav_config";
        const auto result = aether::webdav::transfer(
            action.utf8().get_data(), String(settings["server"]).utf8().get_data(),
            String(settings["directory"]).utf8().get_data(), String(settings["username"]).utf8().get_data(),
            String(settings["password"]).utf8().get_data(), key.utf8().get_data(), path.utf8().get_data(),
            OS::get_singleton()->get_system_ca_certificates().utf8().get_data(), &cancelled);
        return String::utf8(result.c_str());
    }
};

void RegisterAetherWebDAVRequest() { ClassDB::register_class<AetherWebDAVRequest>(); }

} // namespace godot
