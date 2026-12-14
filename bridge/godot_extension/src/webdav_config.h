#pragma once

#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/string.hpp>

namespace godot {
// The script-facing read never returns a stored password. Only resolve it
// inside the native bridge, on the main thread, before dispatching work.
String read_webdav_config();
bool write_webdav_config(const String &json);
Dictionary resolve_webdav_config(const Dictionary &config);
}
