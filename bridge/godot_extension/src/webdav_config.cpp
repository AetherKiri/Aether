#include "webdav_config.h"
#include <godot_cpp/classes/json.hpp>

#if defined(__APPLE__)
#include <cstdlib>
extern "C" char *aether_webdav_config_read();
extern "C" bool aether_webdav_config_write(const char *json);
#elif defined(__ANDROID__)
#include <string>
namespace godot { std::string android_webdav_config(const char *json); }
#elif defined(__linux__)
#include <dlfcn.h>
#elif defined(_WIN32)
#include <windows.h>
#include <wincred.h>
#endif

namespace godot {
namespace {

#if defined(__APPLE__)
String read_secret() {
    char *json = aether_webdav_config_read();
    if (!json) return "error";
    String result = String::utf8(json);
    std::free(json);
    return result;
}

bool write_secret(const String &json) {
    return aether_webdav_config_write(json.utf8().get_data());
}

#elif defined(__ANDROID__)
String read_secret() {
    return String::utf8(android_webdav_config(nullptr).c_str());
}

bool write_secret(const String &json) {
    return android_webdav_config(json.utf8().get_data()).empty();
}

#elif defined(__linux__)
// libsecret is optional. Keep the library loaded for the process lifetime:
// it registers types and callbacks with GLib. No command line or file fallback.
struct SecretService {
    struct Schema;
    struct Error;
    struct Cancellable;
    void *lib = dlopen("libsecret-1.so.0", RTLD_NOW | RTLD_LOCAL);
    template<class T> T symbol(const char *name) {
        return lib ? reinterpret_cast<T>(dlsym(lib, name)) : nullptr;
    }
    using New = Schema *(*)(const char *, int, ...);
    using Lookup = char *(*)(const Schema *, Cancellable *, Error **, ...);
    using Store = int (*)(const Schema *, const char *, const char *, const char *, Cancellable *, Error **, ...);
    using Clear = int (*)(const Schema *, Cancellable *, Error **, ...);
    New create = symbol<New>("secret_schema_new");
    Lookup lookup = symbol<Lookup>("secret_password_lookup_sync");
    Store store = symbol<Store>("secret_password_store_sync");
    Clear clear = symbol<Clear>("secret_password_clear_sync");
    static constexpr auto attribute = "application";
    static constexpr auto app = "org.aether.saves";
    void (*free_password)(char *) = symbol<void (*)(char *)>("secret_password_free");
    void (*free_error)(Error *) = symbol<void (*)(Error *)>("g_error_free");
    // SECRET_SCHEMA_NONE and SECRET_SCHEMA_ATTRIBUTE_STRING both have value 0.
    Schema *schema = create && lookup && store && clear && free_password && free_error
        ? create("org.aether.WebDAV", 0, attribute, 0, nullptr) : nullptr;
};

SecretService &service() {
    static SecretService instance;
    return instance;
}

String read_secret() {
    auto &s = service();
    if (!s.schema) return "error";
    SecretService::Error *error = nullptr;
    char *json = s.lookup(s.schema, nullptr, &error, s.attribute, s.app, nullptr);
    if (error) {
        s.free_error(error);
        return "error";
    }
    if (!json) return {};
    String result = String::utf8(json);
    s.free_password(json);
    return result;
}

bool write_secret(const String &json) {
    auto &s = service();
    if (!s.schema) return false;
    if (!json.is_empty()) {
        return s.store(s.schema, "default", "Aether WebDAV saves", json.utf8().get_data(),
                       nullptr, nullptr, s.attribute, s.app, nullptr) != 0;
    }
    // A locked item can be skipped by clear. Verify it is actually gone.
    s.clear(s.schema, nullptr, nullptr, s.attribute, s.app, nullptr);
    return read_secret().is_empty();
}

#elif defined(_WIN32)
constexpr wchar_t target[] = L"Aether/WebDAV/saves/v1";

String read_secret() {
    PCREDENTIALW record = nullptr;
    if (!CredReadW(target, CRED_TYPE_GENERIC, 0, &record)) {
        return GetLastError() == ERROR_NOT_FOUND ? String() : String("error");
    }
    String json = String::utf8(reinterpret_cast<char *>(record->CredentialBlob), record->CredentialBlobSize);
    CredFree(record);
    return json;
}

bool write_secret(const String &json) {
    if (json.is_empty()) {
        return CredDeleteW(target, CRED_TYPE_GENERIC, 0) || GetLastError() == ERROR_NOT_FOUND;
    }
    CharString bytes = json.utf8();
    if (bytes.length() > CRED_MAX_CREDENTIAL_BLOB_SIZE) return false;
    CREDENTIALW record{};
    record.Type = CRED_TYPE_GENERIC;
    record.TargetName = const_cast<wchar_t *>(target);
    record.CredentialBlob = reinterpret_cast<BYTE *>(bytes.ptrw());
    record.CredentialBlobSize = bytes.length();
    record.Persist = CRED_PERSIST_LOCAL_MACHINE;
    return CredWriteW(&record, 0) != 0;
}

#else
String read_secret() { return "error"; }
bool write_secret(const String &) { return false; }
#endif

Dictionary parse_config(const String &json) {
    // Avoid the static parser's error logging for credential-bearing input.
    Ref<JSON> parser;
    parser.instantiate();
    if (parser->parse(json) != OK || parser->get_data().get_type() != Variant::DICTIONARY) return {};
    return parser->get_data();
}

Dictionary fields(const Dictionary &config) {
    Dictionary result;
    for (const char *key : {"server", "directory", "username", "password"}) {
        if (!config.has(key) || config[key].get_type() != Variant::STRING) return {};
        result[key] = config[key];
    }
    return result;
}

} // namespace

String read_webdav_config() {
    String json = read_secret();
    if (json.is_empty() || json == "error") return json;
    Dictionary config = fields(parse_config(json));
    if (config.is_empty()) return "error";
    config["has_password"] = !String(config["password"]).is_empty();
    config["password"] = "";
    return JSON::stringify(config);
}

Dictionary resolve_webdav_config(const Dictionary &config) {
    Dictionary result = fields(config);
    if (result.is_empty() || !String(result["password"]).is_empty()) return result;
    if (config.get("has_password", false) != Variant(true)) return {};
    // Never reuse credentials after editing the server or user. Only the
    // backup directory may change without re-entering a password.
    Dictionary stored = fields(parse_config(read_secret()));
    if (stored.is_empty() || stored["server"] != result["server"] ||
        stored["username"] != result["username"] || String(stored["password"]).is_empty()) return {};
    result["password"] = stored["password"];
    return result;
}

bool write_webdav_config(const String &json) {
    if (json.is_empty()) return write_secret({});
    Dictionary config = resolve_webdav_config(parse_config(json));
    return !config.is_empty() && write_secret(JSON::stringify(config));
}

} // namespace godot
