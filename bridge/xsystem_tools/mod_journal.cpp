#include "mod_journal.h"
#include "mod_manager.h"

#include <algorithm>
#include <fstream>
#include <set>
#ifdef __APPLE__
#include <sys/clonefile.h>
#endif
#ifdef _WIN32
#include <windows.h>
#endif

namespace aether::xsystem::journal {
std::mutex operation_mutex;

std::string lower(std::string value) {
    for (char &c : value)
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    return value;
}
bool path_exists(const fs::path &path) { return fs::exists(fs::symlink_status(path)); }
std::string relative_name(const fs::path &path) { return path.generic_u8string(); }
fs::path relative_path(const std::string &raw) {
    if (raw.empty() || raw.front() == '/' || raw.front() == '\\' ||
        raw.find(':') != raw.npos || raw.find('\0') != raw.npos)
        throw Failure("unsafe_path", raw);
    std::string name = raw;
    std::replace(name.begin(), name.end(), '\\', '/');
    fs::path result;
    size_t start = 0;
    while (start < name.size()) {
        auto end = name.find('/', start);
        auto part = name.substr(start, end == name.npos ? name.size() - start : end - start);
        if (part.empty() || part == "." || part == "..")
            throw Failure("unsafe_path", raw);
        result /= fs::u8path(part);
        if (end == name.npos) break;
        start = end + 1;
    }
    if (result.empty()) throw Failure("unsafe_path", raw);
    return result;
}
fs::path checked(const fs::path &root, const fs::path &relative) {
    relative_path(relative_name(relative));
    fs::path current = root;
    if (fs::is_symlink(fs::symlink_status(root))) throw Failure("unsafe_path", root.u8string());
    for (const auto &part : relative) {
        current /= part;
        if (fs::is_symlink(fs::symlink_status(current)))
            throw Failure("unsafe_path", current.u8string());
    }
    return current;
}
bool protected_path(const fs::path &path) {
    for (const auto &part : path) {
        auto name = lower(part.u8string());
        if (name.empty() || name.front() == '.' || name == "__macosx" ||
            name == "save" || name == "saves" || name.find("savedata") != name.npos ||
            name == "savefolder" || name == "savedir" || name == "directx")
            return true;
    }
    auto ext = lower(path.extension().u8string());
    static const std::set<std::string> skip = {
        ".sav", ".save", ".asd", ".asdd", ".gds", ".s39", ".bak",
        ".dll", ".exe", ".lnk", ".bat", ".cmd", ".ps1", ".torrent"
    };
    return skip.count(ext) || lower(path.filename().u8string()) == "thumbs.db";
}
void replace(const fs::path &source, const fs::path &destination) {
#ifdef _WIN32
    if (!MoveFileExW(source.c_str(), destination.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        throw Failure("write_failed", destination.u8string());
#else
    fs::rename(source, destination);
#endif
}
void copy_contents(const fs::path &source, const fs::path &destination) {
    fs::create_directories(destination.parent_path());
    if (!fs::is_regular_file(source) || fs::is_symlink(fs::symlink_status(source)))
        throw Failure("unsafe_path", source.u8string());
    fs::remove(destination);
#ifdef __APPLE__
    if (clonefile(source.c_str(), destination.c_str(), 0) == 0) return;
#endif
    fs::copy_file(source, destination);
}
void publish(const fs::path &source, const fs::path &destination, const fs::path &temporary) {
    if (path_exists(destination) && !fs::is_regular_file(destination))
        throw Failure("file_conflict", destination.u8string());
    copy_contents(source, temporary);
    replace(temporary, destination);
}
Json read_json(const fs::path &file) {
    if (fs::file_size(file) > 32 * 1024 * 1024) throw Failure("invalid_manifest");
    std::ifstream stream(file, std::ios::binary);
    auto value = Json::parse(stream, nullptr, false);
    if (!value.is_object()) throw Failure("invalid_manifest");
    return value;
}
void write_json(const fs::path &file, const Json &value) {
    auto temporary = file;
    temporary += ".tmp";
    if (fs::is_symlink(fs::symlink_status(temporary))) throw Failure("unsafe_path");
    std::ofstream stream(temporary, std::ios::binary | std::ios::trunc);
    stream << value.dump(2);
    stream.flush();
    if (!stream) throw Failure("write_failed", file.u8string());
    stream.close();
    replace(temporary, file);
}
bool valid_id(const std::string &id) {
    return !id.empty() && id.size() <= 64 &&
        id.find_first_not_of("0123456789-") == id.npos;
}
Json empty_manifest() { return {{"version", 1}, {"mods", Json::array()}, {"base", Json::object()}}; }
void validate_manifest(const Json &manifest) {
    if (manifest.value("version", 0) != 1 || !manifest.contains("mods") ||
        !manifest["mods"].is_array() || !manifest.contains("base") || !manifest["base"].is_object())
        throw Failure("invalid_manifest");
    std::set<std::string> ids;
    for (const auto &mod : manifest["mods"]) {
        if (!mod.is_object() || !valid_id(mod.value("id", "")) ||
            !mod.contains("files") || !mod["files"].is_array() ||
            !ids.insert(mod.value("id", "")).second ||
            mod["files"].size() > max_files) throw Failure("invalid_manifest");
        std::set<std::string> files;
        for (const auto &name : mod["files"]) {
            auto path = relative_path(name.get<std::string>());
            if (protected_path(path) || !manifest["base"].contains(name.get<std::string>()) ||
                !files.insert(lower(name.get<std::string>())).second)
                throw Failure("invalid_manifest");
        }
    }
    for (auto it = manifest["base"].begin(); it != manifest["base"].end(); ++it)
        if (!it.value().is_boolean() || protected_path(relative_path(it.key())))
            throw Failure("invalid_manifest");
}
// Match Windows game paths on case-sensitive hosts without introducing two overlays.
void prune(const fs::path &store, const Json &manifest) {
    std::set<std::string> ids;
    for (const auto &mod : manifest["mods"]) ids.insert(mod["id"].get<std::string>());
    auto packages = checked(store, "packages");
    if (fs::is_directory(packages))
        for (const auto &entry : fs::directory_iterator(packages))
            if (!ids.count(entry.path().filename().u8string())) fs::remove_all(entry.path());
    auto base = checked(store, "base");
    if (fs::is_directory(base))
        for (const auto &entry : fs::recursive_directory_iterator(base)) {
            if (entry.is_symlink()) throw Failure("unsafe_path");
            if (entry.is_regular_file() && !manifest["base"].contains(relative_name(entry.path().lexically_relative(base))))
                fs::remove(entry.path());
        }
    fs::remove_all(checked(store, "staging"));
    fs::remove_all(checked(store, "rollback"));
}
void recover(const fs::path &root, const fs::path &store) {
    auto pending = store / "pending.json";
    if (!path_exists(pending)) return;
    auto state = read_json(pending);
    if (!state.contains("previous") || !state.contains("files") || !state["files"].is_object())
        throw Failure("invalid_manifest");
    validate_manifest(state["previous"]);
    for (auto it = state["files"].begin(); it != state["files"].end(); ++it) {
        auto rel = relative_path(it.key());
        if (!it.value().is_boolean() || protected_path(rel)) throw Failure("invalid_manifest");
        auto target = checked(root, rel);
        if (it.value().get<bool>()) {
            auto backup = checked(store / "rollback", rel);
            if (!fs::is_regular_file(backup)) throw Failure("recovery_failed", it.key());
            fs::create_directories(target.parent_path());
            publish(backup, target, store / "restore.tmp");
        } else if (path_exists(target)) {
            if (!fs::is_regular_file(target)) throw Failure("recovery_failed", it.key());
            fs::remove(target);
        }
    }
    write_json(store / "manifest.json", state["previous"]);
    fs::remove(pending);
    fs::remove_all(store / "rollback");
}
}

namespace aether::xsystem {
ModRecovery recover_mods_for_launch(const std::string &game_root) {
    using namespace journal;
    std::lock_guard<std::mutex> lock(operation_mutex);
    try {
        const auto root = fs::u8path(game_root);
        const auto store = root / store_name;
        const auto pending = store / "pending.json";
        if (!path_exists(pending)) return {};
        if (!root.is_absolute()) throw Failure("invalid_game");
        checked(root, store_name);
        checked(store, "pending.json");
        if (!fs::is_regular_file(pending)) throw Failure("invalid_manifest");
        for (const auto *name : {"manifest.json", "base", "packages", "rollback", "staging"})
            checked(store, name);
        recover(fs::canonical(root), store);
        prune(store, read_json(store / "manifest.json"));
        return {true, {}};
    } catch (const Failure &error) {
        return {false, error.code};
    } catch (const std::exception &) {
        return {false, "io_failed"};
    }
}
}
