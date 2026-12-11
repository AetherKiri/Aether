#include "aether/native_host/game_cards.h"

#include "aether/native_host/launch_router.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

namespace {

namespace fs = std::filesystem;
using nlohmann::json;
using aether::native_host::LaunchReason;

constexpr auto kTitleMaximumBytes = 1024u;
constexpr auto kEntryMaximumBytes = 4096u;
constexpr auto kLatestUnixSeconds = 253402300799LL;
constexpr auto kMaximumPlaySeconds = 31557600000LL;

std::string ReadString(const json &record, const char *field, size_t maximum) {
    const auto value = record.find(field);
    if (value == record.end() || !value->is_string()) return {};
    const auto &text = value->get_ref<const std::string &>();
    return text.size() <= maximum && text.find('\0') == text.npos ? text : std::string{};
}

std::string Leaf(std::string path) {
    std::replace(path.begin(), path.end(), '\\', '/');
    const auto last = path.find_last_not_of('/');
    if (last == path.npos) return {};
    path.resize(last + 1);
    return path.substr(path.find_last_of('/') + 1);
}

int64_t ReadSeconds(const json &record, const char *field, int64_t maximum) {
    const auto value = record.find(field);
    if (value == record.end() || !value->is_number()) return 0;
    const auto seconds = value->get<double>();
    return seconds > 0 && seconds <= static_cast<double>(maximum) ? static_cast<int64_t>(seconds) : 0;
}

std::string RelativeLaunchFile(std::string path, bool allow_archive_file = false) {
    std::replace(path.begin(), path.end(), '\\', '/');
    if (path.empty() || path.size() > kEntryMaximumBytes || path.find('\0') != path.npos ||
        path.front() == '/' || path.find(":/") != path.npos ||
        (path.size() >= 2 && path[1] == ':')) return {};
    const auto candidate = fs::u8path(path);
    for (const auto &component : candidate) {
        if (component == "..") return {};
    }
    const auto relative = candidate.lexically_normal();
    const auto &files = aether::game_detection::DiskFiles();
    const auto extension = files.Lower(relative.extension().u8string());
    const auto name = relative.generic_u8string();
    if (extension == ".exe" || extension == ".xp3" || extension == ".hcb") return name;
    if (allow_archive_file && !relative.has_parent_path() &&
        aether::native_host::HasDirectoryArchiveExtension(files, name)) return name;
    return {};
}

char *CopyJson(const json &value) {
    const auto text = value.dump();
    auto *output = static_cast<char *>(std::malloc(text.size() + 1));
    if (output) std::memcpy(output, text.c_str(), text.size() + 1);
    return output;
}

json CardHints(const json &records, bool legacy) {
    auto cards = json::array();
    for (const auto &record : records) {
        if (!record.is_object()) continue;
        const auto source = ReadString(record, legacy ? "path" : "locationName", kEntryMaximumBytes);
        const auto location = Leaf(source);
        auto title = ReadString(record, "title", kTitleMaximumBytes);
        if (title.empty() && legacy) title = ReadString(record, "name", kTitleMaximumBytes);
        if (title.empty()) title = location;
        if (title.empty() || (legacy && location.empty())) continue;

        json card{{"title", std::move(title)},
                  {"lastPlayed", ReadSeconds(record, "lastPlayed", kLatestUnixSeconds) * 1000},
                  {"playDurationSeconds", ReadSeconds(record, "playDurationSeconds", kMaximumPlaySeconds)}};
        if (!location.empty()) card["locationName"] = location;
        const bool direct = legacy ? record.value("archiveFileEntry", json{}) == true &&
                                         !source.empty() && source.back() != '/' && source.back() != '\\'
                                   : record.contains("directFile");
        const auto entry = record.find("launchFile");
        if (direct) {
            const auto name = legacy ? location : ReadString(record, "directFile", kEntryMaximumBytes);
            if (name.empty() || name != Leaf(name) || name != RelativeLaunchFile(name, true)) {
                card["invalidLaunchFile"] = true;
            } else {
                card["directFile"] = name;
            }
        } else if (!legacy && record.value("invalidLaunchFile", json{}) == true) {
            card["invalidLaunchFile"] = true;
        } else if (entry != record.end()) {
            if (*entry == "") {
                card["launchFile"] = "";
            } else {
                auto relative = RelativeLaunchFile(ReadString(record, "launchFile", kEntryMaximumBytes));
                if (relative.empty()) card["invalidLaunchFile"] = true;
                else card["launchFile"] = std::move(relative);
            }
        }
        auto startup = aether::native_host::NormalizeQlieStartupScript(
            ReadString(record, "startupScript", kEntryMaximumBytes));
        if (!startup.empty()) card["startupScript"] = std::move(startup);
        cards.push_back(std::move(card));
    }
    return cards;
}

bool InsideDirectory(const fs::path &root, const fs::path &file) {
    const auto relative = file.lexically_relative(root);
    return !relative.empty() && relative != "." && *relative.begin() != "..";
}

char *EntryReply(LaunchReason reason, const std::string &entry = {}) {
    return CopyJson({{"reason", aether::native_host::LaunchReasonName(reason)}, {"launchFile", entry}});
}

} // namespace

extern "C" char *aether_game_cards_parse_json(const char *data, size_t size) {
    if (!data || !size || size > AETHER_GAME_CARDS_MAXIMUM_BYTES || std::memchr(data, 0, size)) return nullptr;
    try {
        const auto document = json::parse(data, data + size, nullptr, false);
        if (document.is_array()) return CopyJson(CardHints(document, true));
        if (!document.is_object() || document.value("format", json{}) != "aether.godot-games") return nullptr;
        const auto version = document.find("version");
        const auto records = document.find("games");
        if (version == document.end() || !version->is_number_integer() || *version != 1 ||
            records == document.end() || !records->is_array()) return nullptr;
        return CopyJson(CardHints(*records, false));
    } catch (...) {
        return nullptr;
    }
}

extern "C" char *aether_game_cards_read_json(const char *path) {
    if (!path || !*path) return nullptr;
    try {
        const auto file = fs::u8path(path);
        if (!fs::is_regular_file(file)) return nullptr;
        const auto size = fs::file_size(file);
        if (size == 0 || size > AETHER_GAME_CARDS_MAXIMUM_BYTES) return nullptr;
        std::string data(static_cast<size_t>(size), '\0');
        std::ifstream input(file, std::ios::binary);
        if (!input.read(data.data(), static_cast<std::streamsize>(size)) ||
            input.peek() != std::char_traits<char>::eof() || input.bad()) return nullptr;
        return aether_game_cards_parse_json(data.data(), data.size());
    } catch (...) {
        return nullptr;
    }
}

extern "C" char *aether_game_cards_validate_entry_json(const char *root, const char *relative) {
    try {
        if (!root || !*root || !relative || !*relative) return EntryReply(LaunchReason::EntryOutsideGame);
        const auto entry = RelativeLaunchFile(relative, true);
        if (entry.empty()) return EntryReply(LaunchReason::EntryOutsideGame);

        std::error_code error;
        const auto canonical_root = fs::canonical(fs::u8path(root), error);
        if (error || !fs::is_directory(canonical_root, error) || error) return EntryReply(LaunchReason::EntryMissing);
        const auto selected = canonical_root / fs::u8path(entry);
        const auto canonical_selected = fs::canonical(selected, error);
        if (error) return EntryReply(LaunchReason::EntryMissing);
        if (!InsideDirectory(canonical_root, canonical_selected)) return EntryReply(LaunchReason::EntryOutsideGame);
        const auto &files = aether::game_detection::DiskFiles();
        const auto path = selected.generic_u8string();
        if (aether::native_host::HasDirectoryArchiveExtension(files, entry)) {
            const aether::native_host::LaunchEnvironment environment{files, {}, {}, {}, {}};
            return files.FileExists(path) && aether::native_host::InspectGameImport(environment, path)
                ? EntryReply(LaunchReason::None, entry) : EntryReply(LaunchReason::UnsupportedEntry);
        }
        const auto result = aether::native_host::ValidateGameLaunchFile(files, canonical_root.generic_u8string(), path);
        return EntryReply(result.reason, result.reason == LaunchReason::None ? result.relative : std::string{});
    } catch (...) {
        return nullptr;
    }
}

extern "C" void aether_game_cards_free_json(char *json) {
    std::free(json);
}
