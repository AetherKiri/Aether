#include "mod_manager.h"
#include "mod_journal.h"
#include <archive.h>
#include <archive_entry.h>
#include <nlohmann/json.hpp>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <set>
#include <stdexcept>
#include <vector>

namespace aether::xsystem {
namespace {
using namespace journal;
constexpr uint64_t max_bytes = 100ull * 1024 * 1024 * 1024;
std::atomic<unsigned> sequence{0};
bool asset(const fs::path &path) {
    static const std::set<std::string> extensions = {
        ".ain", ".afa", ".ald", ".ex", ".fnl", ".bgi", ".wai",
        ".acx", ".pact", ".pms", ".qnt", ".png", ".webp", ".ogg", ".ttf", ".otf"
    };
    return extensions.count(lower(path.extension().u8string())) != 0;
}
std::set<std::string> save_folders(const fs::path &game) {
    std::set<std::string> folders;
    auto trim = [](std::string value) {
        auto first = value.find_first_not_of(" \t\r\n\"");
        return first == value.npos ? std::string() : value.substr(first, value.find_last_not_of(" \t\r\n\"") - first + 1);
    };
    for (const auto &entry : fs::directory_iterator(game)) {
        if (lower(entry.path().extension().u8string()) != ".ini" ||
            entry.is_symlink() || !entry.is_regular_file() || entry.file_size() > 1024 * 1024) continue;
        std::ifstream stream(entry.path(), std::ios::binary);
        std::string line;
        while (std::getline(stream, line)) {
            auto separator = line.find('=');
            if (separator == line.npos) continue;
            auto key = lower(trim(line.substr(0, separator)));
            if (key != "savefolder" && key != "savedir") continue;
            auto value = trim(line.substr(separator + 1));
            if (value.empty() || value == ".") continue;
            try { folders.insert(lower(relative_name(relative_path(value)))); }
            catch (const Failure &) { /* An external save directory is never a MOD target. */ }
        }
    }
    return folders;
}
bool within_save_folder(const fs::path &path, const std::set<std::string> &folders) {
    auto name = lower(relative_name(path));
    for (const auto &folder : folders)
        if (name == folder || name.compare(0, folder.size() + 1, folder + "/") == 0) return true;
    return false;
}
fs::path resolve_destination(const fs::path &root, const fs::path &relative) {
    fs::path current = root, result;
    for (const auto &part : relative) {
        auto selected = part;
        if (fs::is_directory(current)) {
            for (const auto &entry : fs::directory_iterator(current))
                if (lower(entry.path().filename().u8string()) == lower(part.u8string())) {
                    selected = entry.path().filename(); break;
                }
        }
        result /= selected;
        current = checked(root, result);
    }
    return result;
}
std::vector<fs::path> collect(const fs::path &root) {
    std::vector<fs::path> files;
    uint64_t total = 0;
    for (fs::recursive_directory_iterator it(root), end; it != end; ++it) {
        auto rel = it->path().lexically_relative(root);
        if (fs::is_symlink(it->symlink_status())) throw Failure("unsafe_path", rel.u8string());
        if (protected_path(rel)) {
            if (it->is_directory()) it.disable_recursion_pending();
            continue;
        }
        if (it->is_directory()) continue;
        if (!it->is_regular_file()) throw Failure("unsafe_path", rel.u8string());
        total += it->file_size();
        if (total > max_bytes || files.size() >= max_files) throw Failure("too_large");
        files.push_back(rel);
    }
    return files;
}
void extract(const fs::path &source, const fs::path &destination) {
    struct Reader {
        archive *value = archive_read_new();
        ~Reader() { archive_read_free(value); }
    } reader;
    archive_read_support_filter_all(reader.value);
    archive_read_support_format_all(reader.value);
#ifdef _WIN32
    const int opened = archive_read_open_filename_w(reader.value, source.c_str(), 128 * 1024);
#else
    const int opened = archive_read_open_filename(reader.value, source.c_str(), 128 * 1024);
#endif
    if (opened != ARCHIVE_OK)
        throw Failure("invalid_archive", archive_error_string(reader.value) ? archive_error_string(reader.value) : "");
    archive_entry *entry;
    uint64_t total = 0;
    size_t count = 0;
    int status;
    std::vector<char> buffer(1024 * 1024);
    while ((status = archive_read_next_header(reader.value, &entry)) == ARCHIVE_OK) {
        const char *name = archive_entry_pathname_utf8(entry);
        if (!name) name = archive_entry_pathname(entry);
        if (!name) throw Failure("unsafe_path");
        auto relative = relative_path(name);
        if (archive_entry_symlink(entry) || archive_entry_hardlink(entry))
            throw Failure("unsafe_path", name);
        if (protected_path(relative)) { archive_read_data_skip(reader.value); continue; }
        auto type = archive_entry_filetype(entry);
        if (type == AE_IFDIR) continue;
        if (type != AE_IFREG) throw Failure("unsafe_path", name);
        if (++count > max_files || archive_entry_size(entry) < 0 ||
            uint64_t(archive_entry_size(entry)) > max_bytes) throw Failure("too_large");
        auto output = checked(destination, relative);
        if (path_exists(output)) throw Failure("file_conflict", name);
        fs::create_directories(output.parent_path());
        std::ofstream stream(output, std::ios::binary);
        la_ssize_t size;
        while ((size = archive_read_data(reader.value, buffer.data(), buffer.size())) > 0) {
            total += size;
            if (total > max_bytes) throw Failure("too_large");
            stream.write(buffer.data(), size);
            if (!stream) throw Failure("write_failed", name);
        }
        if (size < 0) throw Failure("invalid_archive", name);
        stream.close();
        if (!stream) throw Failure("write_failed", name);
    }
    if (status != ARCHIVE_EOF) throw Failure("invalid_archive");
}
fs::path find_root(const fs::path &root, const fs::path &game) {
    auto files = collect(root);
    std::set<fs::path> parents;
    bool has_asset = false;
    for (const auto &file : files) {
        has_asset |= asset(file);
        auto ext = lower(file.extension().u8string());
        if (ext == ".ain" || ext == ".afa" || ext == ".ald" || ext == ".ex")
            parents.insert(file.parent_path());
    }
    if (!has_asset) throw Failure("no_assets");
    // Resource-only folders retain their paths (for example data/face.png).
    if (parents.empty()) return root;
    fs::path prefix = *parents.begin();
    for (const auto &parent : parents) {
        while (!prefix.empty()) {
            auto rel = parent.lexically_relative(prefix);
            if (!rel.empty() && *rel.begin() != "..") break;
            prefix = prefix.parent_path();
        }
    }
    if (!prefix.empty() && fs::is_directory(game / resolve_destination(game, *prefix.begin()))) return root;
    return root / prefix;
}
void apply(const fs::path &root, const fs::path &store, const Json &before,
           const Json &after, const std::set<std::string> &affected) {
    fs::remove_all(store / "rollback");
    Json pending = {{"previous", before}, {"files", Json::object()}};
    for (const auto &name : affected) {
        auto rel = relative_path(name), target = checked(root, rel);
        bool present = path_exists(target);
        if (present) copy_contents(target, checked(store / "rollback", rel));
        pending["files"][name] = present;
    }
    write_json(store / "pending.json", pending);
    try {
        for (const auto &name : affected) {
            auto rel = relative_path(name), target = checked(root, rel);
            fs::path source;
            for (auto it = after["mods"].rbegin(); it != after["mods"].rend(); ++it)
                if (std::find((*it)["files"].begin(), (*it)["files"].end(), name) != (*it)["files"].end()) {
                    source = checked(store / "packages" / (*it)["id"].get<std::string>(), rel);
                    break;
                }
            if (source.empty() && after["base"].value(name, before["base"].value(name, false)))
                source = checked(store / "base", rel);
            if (source.empty()) {
                if (path_exists(target) && !fs::is_regular_file(target)) throw Failure("file_conflict", name);
                fs::remove(target);
            } else {
                fs::create_directories(target.parent_path());
                publish(source, target, store / "apply.tmp");
            }
        }
        write_json(store / "manifest.json", after);
        fs::remove(store / "pending.json");
    } catch (...) {
        try { recover(root, store); }
        catch (...) { throw Failure("recovery_failed", store.u8string()); }
        throw;
    }
    // Once the journal is removed, cleanup failure must not turn a committed
    // operation into an apparent failure. The next operation prunes leftovers.
    std::error_code cleanup;
    fs::remove_all(store / "rollback", cleanup);
}
Json run(const fs::path &requested, const std::string &operation, const fs::path &argument) {
    if (!requested.is_absolute() || !fs::is_directory(requested) ||
        fs::is_symlink(fs::symlink_status(requested))) throw Failure("invalid_game");
    auto root = fs::canonical(requested);
    auto store = checked(root, store_name);
    if (!path_exists(store) && operation == "list") return {{"ok", true}, {"mods", Json::array()}};
    fs::create_directories(store);
    for (const auto &name : {"manifest.json", "pending.json", "base", "packages", "rollback", "staging"})
        checked(store, name);
    recover(root, store);
    Json before = path_exists(store / "manifest.json") ? read_json(store / "manifest.json") : empty_manifest();
    validate_manifest(before);
    prune(store, before);
    if (operation == "list") return {{"ok", true}, {"mods", before["mods"]}};
    if (operation != "install" && operation != "uninstall") throw Failure("invalid_operation");
    Json after = before;
    std::set<std::string> affected;
    fs::path package;
    std::string installed_id;
    if (operation == "install") {
        if (!argument.is_absolute() || !path_exists(argument) || fs::is_symlink(fs::symlink_status(argument)))
            throw Failure("invalid_source");
        auto source = fs::canonical(argument);
        auto from_game = source.lexically_relative(root);
        auto contains_game = root.lexically_relative(source);
        if ((!from_game.empty() && *from_game.begin() != "..") ||
            (!contains_game.empty() && *contains_game.begin() != ".."))
            throw Failure("source_overlaps_game");
        fs::remove_all(store / "staging");
        fs::create_directories(store / "staging");
        auto input = source;
        if (!fs::is_directory(source)) {
            if (asset(source))
                copy_contents(source, store / "staging" / source.filename());
            else extract(source, store / "staging");
            input = store / "staging";
        }
        auto mod_root = find_root(input, root);
        auto files = collect(mod_root);
        const auto saves = save_folders(root);
        files.erase(std::remove_if(files.begin(), files.end(), [&](const fs::path &path) {
            return within_save_folder(path, saves);
        }), files.end());
        if (files.empty()) throw Failure("no_assets");
        installed_id = std::to_string(std::chrono::system_clock::now().time_since_epoch().count()) +
            "-" + std::to_string(++sequence);
        package = store / "packages" / installed_id;
        Json names = Json::array();
        std::set<std::string> folded;
        for (const auto &rel : files) {
            auto resolved = resolve_destination(root, rel);
            auto name = relative_name(resolved);
            if (!folded.insert(lower(name)).second) throw Failure("file_conflict", name);
            auto target = checked(root, resolved);
            if (path_exists(target) && !fs::is_regular_file(target)) throw Failure("file_conflict", name);
            copy_contents(checked(mod_root, rel), checked(package, resolved));
            if (!after["base"].contains(name)) {
                bool present = path_exists(target);
                if (present) copy_contents(target, checked(store / "base", resolved));
                after["base"][name] = present;
            }
            names.push_back(name);
            affected.insert(name);
        }
        after["mods"].push_back({{"id", installed_id}, {"name", source.filename().u8string()},
            {"source", source.u8string()}, {"files", names},
            {"installed_at", std::chrono::system_clock::to_time_t(std::chrono::system_clock::now())}});
    } else {
        auto id = argument.u8string();
        if (!valid_id(id)) throw Failure("invalid_mod");
        auto &mods = after["mods"];
        auto found = std::find_if(mods.begin(), mods.end(), [&](const Json &mod) { return mod["id"] == id; });
        if (found == mods.end()) throw Failure("invalid_mod");
        for (const auto &name : (*found)["files"]) affected.insert(name.get<std::string>());
        mods.erase(found);
        package = store / "packages" / id;
    }
    std::set<std::string> live;
    for (const auto &mod : after["mods"])
        for (const auto &name : mod["files"]) live.insert(name.get<std::string>());
    Json old_base = after["base"];
    for (auto it = old_base.begin(); it != old_base.end(); ++it)
        if (!live.count(it.key())) after["base"].erase(it.key());
    apply(root, store, before, after, affected);
    std::error_code cleanup;
    if (operation == "uninstall") fs::remove_all(package, cleanup);
    fs::remove_all(store / "staging", cleanup);
    for (auto it = old_base.begin(); it != old_base.end(); ++it)
        if (!live.count(it.key())) fs::remove(checked(store / "base", relative_path(it.key())), cleanup);
    return {{"ok", true}, {"mods", after["mods"]}, {"installed_id", installed_id}};
}
}
std::string mod_operation(const std::string &root, const std::string &operation, const std::string &argument) {
    std::lock_guard<std::mutex> lock(operation_mutex);
    try { return run(fs::u8path(root), operation, fs::u8path(argument)).dump(); }
    catch (const Failure &error) { return Json({{"ok", false}, {"error", error.code}, {"detail", error.what()}}).dump(); }
    catch (const std::exception &error) { return Json({{"ok", false}, {"error", "io_failed"}, {"detail", error.what()}}).dump(); }
}
}
