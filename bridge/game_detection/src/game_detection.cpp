#include "aether/game_detection.h"
#include "path_utils.h"

#include "engine_runtime_provider.h"
#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <optional>

namespace aether::game_detection {
namespace {

using namespace std::string_view_literals;
using namespace paths;
using Json = nlohmann::json;
using Names = std::vector<std::string>;
constexpr size_t kMaxText = 1024 * 1024;
constexpr uint64_t kMaxAsarBytes = 32ull * 1024 * 1024 * 1024;

bool StartsWith(std::string_view value, std::string_view prefix) {
    return value.substr(0, prefix.size()) == prefix;
}

bool EndsWith(std::string_view value, std::string_view suffix) {
    return value.size() >= suffix.size() && value.substr(value.size() - suffix.size()) == suffix;
}

bool Has(const Names &names, std::string_view value) {
    return std::find(names.begin(), names.end(), value) != names.end();
}

bool HasExtension(const Names &names, std::string_view extension) {
    return std::any_of(names.begin(), names.end(), [&](const auto &name) {
        return Extension(name) == extension;
    });
}

Names FileNames(const Files &files, const std::string &root) {
    Names names;
    for (const auto &entry : files.List(root, false)) {
        if (!entry.directory) {
            names.push_back(files.Lower(entry.name));
        }
    }
    return names;
}

std::string ValueAfter(const Files &files, std::string_view text, std::string_view key) {
    while (!text.empty()) {
        const auto end = text.find('\n');
        const auto line = text.substr(0, end);
        const auto equal = line.find('=');
        if (equal != line.npos && files.Lower(Trim(line.substr(0, equal))) == key) {
            return std::string(Trim(line.substr(equal + 1)));
        }
        if (end == text.npos) {
            break;
        }
        text.remove_prefix(end + 1);
    }
    return {};
}

std::string ReadText(const Files &files, const std::string &path) {
    auto file = files.Open(path);
    if (!file || file->Size() > kMaxText) {
        return {};
    }
    auto text = file->Read(0, static_cast<size_t>(file->Size()));
    if (StartsWith(text, "\xef\xbb\xbf"sv)) {
        text.erase(0, 3);
    }
    return text;
}

std::optional<uint32_t> UnsignedLE(File &file, uint64_t offset, size_t width) {
    const auto bytes = file.Read(offset, width);
    if (bytes.size() != width) {
        return std::nullopt;
    }
    uint32_t value = 0;
    for (size_t index = 0; index < width; ++index) {
        value |= static_cast<uint32_t>(static_cast<unsigned char>(bytes[index])) << (8 * index);
    }
    return value;
}

Json ParseLegacyJson(std::string_view text) {
    auto parsed = Json::parse(text, nullptr, false);
    if (!parsed.is_discarded()) {
        return parsed;
    }

    // Godot JSON also accepts trailing commas and literal control characters
    // in strings. Normalize only those forms before the same JSON parse.
    std::string normalized;
    bool quoted = false;
    bool escaped = false;
    for (size_t i = 0; i < text.size(); ++i) {
        const auto byte = static_cast<unsigned char>(text[i]);
        if (quoted && !escaped && byte < 32) {
            constexpr char hex[] = "0123456789abcdef";
            normalized += "\\u00";
            normalized += hex[byte >> 4];
            normalized += hex[byte & 15];
            continue;
        }
        if (!quoted && byte == ',') {
            const auto next = text.find_first_not_of(" \t\r\n", i + 1);
            const auto prev = normalized.find_last_not_of(" \t\r\n");
            if (next != text.npos && prev != normalized.npos &&
                (text[next] == '}' || text[next] == ']') &&
                normalized[prev] != '{' && normalized[prev] != '[') {
                continue;
            }
        }
        if (byte == '"' && !escaped) {
            quoted = !quoted;
        }
        escaped = quoted && byte == '\\' && !escaped;
        normalized += static_cast<char>(byte);
    }
    return Json::parse(normalized, nullptr, false);
}

std::optional<uint64_t> AsarInteger(const Json &value) {
    if (value.is_string()) {
        const auto &text = value.get_ref<const std::string &>();
        if (text.empty() || text.size() > 16) {
            return std::nullopt;
        }
        uint64_t number = 0;
        for (const auto digit : text) {
            if (digit < '0' || digit > '9') {
                return std::nullopt;
            }
            number = number * 10 + digit - '0';
        }
        return number;
    }
    if (value.is_number()) {
        const auto number = value.get<double>();
        if (number >= 0 && number <= kMaxAsarBytes &&
            number == static_cast<uint64_t>(number)) {
            return static_cast<uint64_t>(number);
        }
    }
    return std::nullopt;
}

constexpr std::array kTyranoMarkers = {
    "index.html"sv, "tyrano/tyrano.js"sv, "tyrano/plugins/kag/kag.js"sv,
    "data/system/Config.tjs"sv,
};

struct AsarIndex {
    uint64_t available;
    uint64_t total = 0;
    size_t members = 0;
    std::array<bool, kTyranoMarkers.size()> markers{};

    bool ReadDirectory(const Json &node, const std::string &prefix, int depth) {
        if (depth > 64 || !node.is_object()) {
            return false;
        }
        const auto files = node.find("files");
        if (files == node.end() || !files->is_object()) {
            return false;
        }
        for (auto it = files->begin(); it != files->end(); ++it) {
            const auto &name = it.key();
            if (name.empty() || name == "." || name == ".." ||
                name.find_first_of("/\\:") != name.npos || name.find('\0') != name.npos ||
                !it->is_object() || it->contains("link")) {
                return false;
            }
            const std::string relative = prefix + name;
            if (it->contains("files")) {
                if (!ReadDirectory(*it, relative + "/", depth + 1)) {
                    return false;
                }
                continue;
            }
            if (++members > 100000 || !ReadFile(*it)) {
                return false;
            }
            const auto marker = std::find(kTyranoMarkers.begin(), kTyranoMarkers.end(), relative);
            if (marker != kTyranoMarkers.end()) {
                markers[marker - kTyranoMarkers.begin()] = true;
            }
        }
        return true;
    }

    bool ReadFile(const Json &entry) {
        const auto size = AsarInteger(entry.value("size", Json{}));
        if (!size || *size > kMaxAsarBytes - total) {
            return false;
        }
        if (entry.value("unpacked", Json{}) != Json(true)) {
            const auto offset = AsarInteger(entry.value("offset", Json{}));
            if (!offset || *offset > available || *size > available - *offset) {
                return false;
            }
        }
        total += *size;
        return true;
    }
};

// Some Artemis localizations store an external EVB under an XP3 name.
// A real or unreadable XP3 must retain the existing engine precedence.
bool HasOnlyVirtualXp3Files(const Files &files, const std::string &root) {
    bool found = false;
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory || files.Lower(Extension(entry.name)) != "xp3") continue;
        auto file = files.Open(Join(root, entry.name));
        if (!file || file->Read(0, 4) != "EVB\0"sv) return false;
        found = true;
    }
    return found;
}

bool IsTyranoArchive(const Files &files, const std::string &path) {
    auto file = files.Open(path);
    if (!file || file->Size() < 16 || UnsignedLE(*file, 0, 4) != 4) {
        return false;
    }
    const uint64_t header = UnsignedLE(*file, 4, 4).value_or(0);
    const uint32_t pickle = UnsignedLE(*file, 8, 4).value_or(0);
    const uint32_t json_size = UnsignedLE(*file, 12, 4).value_or(0);
    if (header < 8 || header > 16 * kMaxText || header % 4 != 0 ||
        8 + header > file->Size() || pickle != header - 4 ||
        json_size < 2 || json_size > header - 8 || header - 8 - json_size > 3) {
        return false;
    }
    AsarIndex index{file->Size() - 8 - header};
    return index.ReadDirectory(ParseLegacyJson(file->Read(16, json_size)), "", 0) &&
           std::all_of(index.markers.begin(), index.markers.end(), [](bool present) { return present; });
}

bool HasRenpyScripts(const Files &files, const std::string &root, int depth) {
    const auto entries = files.List(root, false);
    for (const auto &entry : entries) {
        if (entry.directory) {
            continue;
        }
        const auto extension = files.Lower(Extension(entry.name));
        if (extension == "rpy") {
            return true;
        }
        if (extension == "rpyc" || extension == "rpa") {
            auto file = files.Open(Join(root, entry.name));
            const auto signature = file ? file->Read(0, 10) : std::string();
            if ((extension == "rpyc" && StartsWith(signature, "RENPY RPC2")) ||
                (extension == "rpa" && (StartsWith(signature, "RPA-3.0 ") ||
                                        StartsWith(signature, "RPA-2.0 ") ||
                                        StartsWith(signature, "RPA-R.A ")))) {
                return true;
            }
        }
    }
    if (depth == 0) {
        return false;
    }
    constexpr std::array ignored = {"cache"sv, "saves"sv, "savedata"sv, "renpy"sv, "lib"sv, ".git"sv};
    for (const auto &entry : entries) {
        if (entry.directory && !entry.symlink &&
            std::find(ignored.begin(), ignored.end(), entry.name) == ignored.end() &&
            HasRenpyScripts(files, Join(root, entry.name), depth - 1)) {
            return true;
        }
    }
    return false;
}

bool IsHcb(File &file) {
    const auto length = file.Size();
    if (length < 17 || length > 64 * kMaxText) {
        return false;
    }
    const auto descriptor = UnsignedLE(file, 0, 4).value_or(0);
    if (descriptor < 4 || descriptor > length - 13) {
        return false;
    }
    const auto start = UnsignedLE(file, descriptor, 4).value_or(0);
    if (start < 4 || start >= descriptor || UnsignedLE(file, descriptor + 8, 1).value_or(16) > 15) {
        return false;
    }
    uint64_t position = descriptor + 11 + UnsignedLE(file, descriptor + 10, 1).value_or(0);
    if (position + 4 > length) {
        return false;
    }
    const auto syscalls = UnsignedLE(file, position, 2).value_or(0);
    position += 2;
    for (uint32_t index = 0; index < syscalls; ++index) {
        if (position + 2 > length) {
            return false;
        }
        position += 2 + UnsignedLE(file, position + 1, 1).value_or(0);
        if (position + 2 > length) {
            return false;
        }
    }
    return position + 2 <= length;
}

std::string HcbLaunchFile(const Files &files, const std::string &root, const std::string &requested) {
    Names entries;
    for (const auto &entry : files.List(root, true)) {
        if (!entry.directory && files.Lower(Extension(entry.name)) == "hcb") {
            auto file = files.Open(Join(root, entry.name));
            if (file && IsHcb(*file)) {
                entries.push_back(entry.name);
            }
        }
    }
    std::sort(entries.begin(), entries.end());
    if (files.FileExists(requested) && Has(entries, FileName(requested))) {
        return std::string(FileName(requested));
    }
    const auto visible = std::find_if(entries.begin(), entries.end(), [](const auto &entry) {
        return !StartsWith(entry, ".");
    });
    return visible != entries.end() ? *visible : (entries.empty() ? "" : entries.front());
}

bool IsN2Profile(const Json &profile) {
    if (!profile.is_object() || !profile.contains("activeProfile")) {
        return false;
    }
    const auto &active = profile["activeProfile"];
    Json selected = profile;
    if (!active.is_null()) {
        const auto profiles = profile.find("profiles");
        if (!active.is_string() || profiles == profile.end() || !profiles->is_object()) {
            return false;
        }
        const auto entry = profiles->find(active.get_ref<const std::string &>());
        if (entry == profiles->end() || !entry->is_object()) {
            return false;
        }
        selected.update(*entry);
    }
    return selected.value("product.name", Json{}).is_string() &&
           selected.value("designResolution", Json{}).is_string();
}

bool IsSystemNnnDirectory(const Files &files, const std::string &root) {
    if (files.FileExists(Join(root, "spt/sys.spt"))) return true;
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory && files.Lower(entry.name) == "spt" &&
            Has(FileNames(files, Join(root, entry.name)), "sys.spt")) return true;
    }
    return false;
}

bool IsWarcArchive(const Files &files, const std::string &path) {
    auto file = files.Open(path);
    if (!file || file->Size() < 8) return false;
    const auto header = file->Read(0, 8);
    if (header.size() != 8) return false;
    return StartsWith(header, "WARC 1.") && header[7] >= '0' && header[7] <= '7';
}

bool IsShiinaRioEngineIni(const Files &files, const std::string &path) {
    auto file = files.Open(path);
    if (!file || file->Size() == 0 || file->Size() > kMaxText) return false;
    std::string_view text;
    auto content = file->Read(0, static_cast<size_t>(std::min<uint64_t>(file->Size(), 64 * 1024)));
    text = content;
    if (StartsWith(text, "\xef\xbb\xbf"sv)) text.remove_prefix(3);
    // "[椎名里緒" in Shift-JIS (CP932) and UTF-8, plus "[rio shiina" (ASCII case-insensitive).
    constexpr std::string_view kSjisHeader("\x5b\x92\xc5\x96\xbc\x97\xa2\x8f\x8f", 9);
    constexpr std::string_view kUtf8Header("\x5b\xe6\xa4\x8e\xe5\x90\x8d\xe9\x87\x8c\xe7\xb7\x92", 13);
    constexpr std::string_view kAsciiHeader("[rio shiina", 11);
    while (!text.empty()) {
        const auto end = text.find('\n');
        const auto line = Trim(text.substr(0, end));
        if (!line.empty() && line.front() != ';') {
            return StartsWith(line, kSjisHeader) ||
                   StartsWith(line, kUtf8Header) ||
                   StartsWith(files.Lower(line), kAsciiHeader);
        }
        if (end == text.npos) break;
        text.remove_prefix(end + 1);
    }
    return false;
}

bool IsShiinaRioDirectory(const Files &files, const std::string &root) {
    bool has_warc = false;
    bool has_ini = false;
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory) continue;
        const auto ext = files.Lower(Extension(entry.name));
        if (!has_warc && ext == "war") {
            has_warc = IsWarcArchive(files, Join(root, entry.name));
        } else if (!has_ini && ext == "ini") {
            has_ini = IsShiinaRioEngineIni(files, Join(root, entry.name));
        }
        if (has_warc && has_ini) return true;
    }
    return false;
}

bool IsN2Directory(const Files &files, const std::string &root) {
    int npa = 0;
    int pak = 0;
    Names names;
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory) {
            continue;
        }
        const auto name = files.Lower(entry.name);
        names.push_back(name);
        if (name == "aether-n2system.json" ||
            (name == "profiles.json" && IsN2Profile(ParseLegacyJson(ReadText(files, Join(root, entry.name)))))) {
            return true;
        }
        if (name == "script.pak" || name == "system.pak") {
            auto file = files.Open(Join(root, entry.name));
            if (file && file->Size() >= 0x108 && UnsignedLE(*file, 0, 4) == 3 &&
                UnsignedLE(*file, 0x104, 4) == 100) {
                ++pak;
            }
        }
        if (name == "nss.npa" || name == "system.npa") {
            auto file = files.Open(Join(root, entry.name));
            if (file && file->Read(0, 7) == "NPA\x01\0\0\0"sv) {
                ++npa;
            }
        }
    }
    return npa == 2 || (pak == 2 &&
           (Has(names, "sys.ini") || Has(names, "sys_cn.ini")) &&
           (Has(names, "game.ini") || Has(names, "game_cn.ini")));
}

bool IsCmvs(const Files &files, const std::string &root) {
    const auto pack = Join(root, "data/pack");
    auto archive = files.Open(Join(pack, "script.cpz"));
    if (!archive || archive->Read(0, 3) != "CPZ") {
        return false;
    }
    for (auto name : {"start.ps3", "start.ps2"}) {
        auto script = files.Open(Join(pack, name));
        if (script && script->Read(0, 4) == "PS2A") {
            return true;
        }
    }
    return false;
}

bool IsCompiledYuris(const Files &files, const std::string &root, const Names &names) {
    for (auto name : {"ysbin/yscfg.ybn", "ysbin/ysc.ybn", "yscfg.ybn", "ysc.ybn"}) {
        auto script = files.Open(Join(root, name));
        if (script && script->Size() >= 16) {
            const auto magic = script->Read(0, 4);
            if (magic == "YSCF" || magic == "YSCM") {
                return true;
            }
        }
    }
    const auto has_pack = [&](const std::string &base, const Names &entries) {
        for (const auto &name : entries) {
            if (Extension(name) == "ypf") {
                // The Godot scanner opens the folded name on this path.
                auto archive = files.Open(Join(base, name));
                if (archive && archive->Size() >= 32 && archive->Read(0, 4) == "YPF\0"sv) {
                    return true;
                }
            }
        }
        return false;
    };
    const auto pac = Join(root, "pac");
    return has_pack(root, names) || has_pack(pac, FileNames(files, pac));
}

bool IsCatSystem(const Names &names) {
    const bool has_int = HasExtension(names, "int");
    const bool boot = Has(names, "boot.dfn");
    return (Has(names, "cs2.exe") && (has_int || boot)) ||
           (boot && Has(names, "kcs.int") && (Has(names, "cs2confx.dll") || has_int));
}

std::string KiriKiriLaunchFile(const Files &files, const std::string &root, const Names &names) {
    if (Has(names, "startup.tjs") || Has(FileNames(files, Join(root, "data")), "startup.tjs")) {
        return {};
    }
    std::string executable;
    std::string archive;
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory) {
            continue;
        }
        const auto lower = files.Lower(entry.name);
        if (lower == "data.xp3") {
            return entry.name;
        }
        if (Extension(lower) == "xp3" && archive.empty()) {
            archive = entry.name;
        }
        // A later native provider may reuse the fallback launch metadata.
        // Neither the patch remover nor the uninstall program is a launcher.
        if (Extension(lower) == "exe" && executable.empty() && lower != "patchuninstaller.exe" &&
            lower != "uninstaller.exe" && lower != "uninstall.exe" && lower != "unins000.exe") {
            executable = entry.name;
        }
    }
    return archive.empty() ? executable : archive;
}

bool IsUnityData(const Files &files, const std::string &data) {
    if (!files.FileExists(Join(data, "Managed/Assembly-CSharp.dll")) &&
        !files.FileExists(Join(data, "Managed/UnityEngine.dll")) &&
        !files.FileExists(Join(data, "Managed/UnityEngine.CoreModule.dll")) &&
        !files.FileExists(Join(data, "il2cpp_data/Metadata/global-metadata.dat"))) {
        return false;
    }
    if (auto managers = files.Open(Join(data, "globalgamemanagers"))) {
        const auto header = managers->Read(8, 4);
        if (header.size() == 4 && header.substr(0, 3) == "\0\0\0"sv &&
            static_cast<unsigned char>(header[3]) >= 9 &&
            static_cast<unsigned char>(header[3]) <= 22 && managers->Size() >= 32) {
            return true;
        }
    }
    auto bundle = files.Open(Join(data, "data.unity3d"));
    return bundle && bundle->Read(0, 8) == "UnityFS\0"sv;
}


void Match(Result &result, const char *engine, const char *signal) {
    result.engine = engine;
    result.signals.emplace_back(signal);
}

} // namespace

std::string UnityDirectory(const Files &files, const std::string &root, const std::string &path) {
    std::string_view base = root;
    while (!base.empty() && (base.back() == '/' || base.back() == '\\')) base.remove_suffix(1);
    if (EndsWith(files.Lower(FileName(base)), "_data") && IsUnityData(files, root)) {
        return ".";
    }
    std::string selected;
    if (files.Lower(Extension(path)) == "exe" && path != root) {
        const auto name = FileName(path);
        selected = files.Lower(name.substr(0, name.size() - 4)) + "_data";
    }
    std::vector<std::string> candidates;
    const auto collect = [&](const std::string &relative) {
        const auto parent = relative.empty() ? root : Join(root, relative);
        const auto first = candidates.size();
        const auto entries = files.List(parent, false);
        for (const auto &entry : entries) {
            const auto name = files.Lower(entry.name);
            if (entry.directory && !entry.symlink && EndsWith(name, "_data") && (selected.empty() || selected == name) &&
                IsUnityData(files, Join(parent, entry.name))) {
                candidates.push_back(relative.empty() ? entry.name : Join(relative, entry.name));
            }
        }
        // A translation may leave the original data beside the installed
        // player. Resolve only a unique pair within this directory.
        if (candidates.size() - first <= 1 || !selected.empty()) return;
        Names players;
        for (const auto &entry : entries) {
            if (!entry.directory && files.Lower(Extension(entry.name)) == "exe")
                players.push_back(files.Lower(entry.name.substr(0, entry.name.size() - 4)) + "_data");
        }
        std::optional<std::string> paired;
        for (size_t i = first; i < candidates.size(); ++i) {
            const auto name = files.Lower(FileName(candidates[i]));
            if (std::find(players.begin(), players.end(), name) == players.end()) continue;
            if (paired) return;
            paired = candidates[i];
        }
        if (paired) {
            candidates.resize(first);
            candidates.push_back(*paired);
        }
    };
    collect({});
    // Archives can add an outer folder (including a second copy of the
    // product name). Follow only a unique wrapper, never a collection or
    // an explicit executable. Preserve Game/<product> launcher layouts.
    std::string prefix;
    for (int depth = 0; depth < 2 && candidates.empty() && selected.empty(); ++depth) {
        const auto parent = prefix.empty() ? root : Join(root, prefix);
        std::string child;
        bool multiple = false;
        for (const auto &entry : files.List(parent, false)) {
            if (!entry.directory || entry.symlink || entry.name.empty() || entry.name.front() == '.' ||
                entry.name == "__MACOSX") continue;
            const auto lower = files.Lower(entry.name);
            if (lower == "savedata" || EndsWith(lower, "_data")) continue;
            if (entry.name == "Game") {
                const auto game = prefix.empty() ? entry.name : Join(prefix, entry.name);
                collect(game);
                for (const auto &product : files.List(Join(root, game), false)) {
                    if (product.directory && !product.symlink && !EndsWith(files.Lower(product.name), "_data"))
                        collect(Join(game, product.name));
                    if (candidates.size() > 1) return {};
                }
                return candidates.size() == 1 ? candidates.front() : std::string{};
            }
            multiple |= !child.empty();
            child = entry.name;
        }
        if (multiple || child.empty()) break;
        prefix = prefix.empty() ? child : Join(prefix, child);
        collect(prefix);
    }
    return candidates.size() == 1 ? candidates.front() : std::string{};
}

std::string Files::Lower(std::string_view text) const {
    std::string lower;
    for (size_t index = 0; index < text.size(); ++index) {
        const char byte = text[index];
        const auto rest = text.substr(index);
        if (StartsWith(rest, "\xc4\xb0"sv)) {
            lower += 'i';
            ++index;
        } else if (StartsWith(rest, "\xe2\x84\xaa"sv)) {
            lower += 'k';
            index += 2;
        } else {
            lower += byte >= 'A' && byte <= 'Z' ? byte + ('a' - 'A') : byte;
        }
    }
    return lower;
}

std::string TyranoEntry(const Files &files, const std::string &root) {
    for (auto entry : {"index.html", "resources/app/index.html", "app/index.html"}) {
        const auto base = Parent(Join(root, entry));
        if (std::all_of(kTyranoMarkers.begin(), kTyranoMarkers.end(), [&](auto marker) {
                return files.FileExists(Join(base, marker));
            })) {
            return entry;
        }
    }
    for (auto entry : {"resources/app.asar", "app.asar"}) {
        if (IsTyranoArchive(files, Join(root, entry))) {
            return entry;
        }
    }
    return {};
}

std::string RenpyDirectory(const Files &files, const std::string &root) {
    for (auto relative : {"game"sv, "Contents/Resources/autorun/game"sv, "."sv}) {
        const int depth = relative != "." || files.Lower(FileName(root)) == "game" ? 3 : 0;
        if (HasRenpyScripts(files, Join(root, relative), depth)) {
            return std::string(relative);
        }
    }
    return {};
}

std::string HcbEntry(const Files &files, const std::string &root) {
    return HcbLaunchFile(files, root, root);
}

std::string GodotPackEntry(const Files &files, const std::string &root, const std::string &preferred_file) {
    Names packs;
    for (const auto &entry : files.List(root, false)) {
        if (!entry.directory && files.Lower(Extension(entry.name)) == "pck") packs.push_back(entry.name);
    }
    std::sort(packs.begin(), packs.end());
    std::stable_partition(packs.begin(), packs.end(), [&](const auto &name) {
        const auto stem = name.substr(0, name.size() - 4);
        return files.Lower(stem) == files.Lower(FileName(root)) ||
                files.FileExists(Join(root, stem + ".exe"));
    });
    const auto preferred = std::find(packs.begin(), packs.end(), FileName(preferred_file));
    if (preferred != packs.end()) std::rotate(packs.begin(), preferred, preferred + 1);
    for (const auto &name : packs) {
        auto file = files.Open(Join(root, name));
        if (file && file->Size() >= 96 && file->Read(0, 4) == "GDPC") {
            return name;
        }
    }
    return {};
}

bool IsLiveMakerDirectory(const Files &files, const std::string &root) {
    // A VF archive can be appended to the player EXE or shipped separately.
    // Save files also contain VF data. Never treat one as a game archive.
    for (const auto &entry : files.List(root, false)) {
        if (entry.directory) continue;
        const auto name = files.Lower(entry.name);
        const auto ext = Extension(name);
        if ((ext != "exe" && ext != "dat" && ext != "ext") ||
            name == "save.dat" || name == "install.dat") continue;
        const auto path = Join(root, entry.name);
        if (!files.FileExists(path)) continue;
        auto file = files.Open(path);
        if (!file || file->Size() < 32) continue;
        uint64_t end = file->Size();
        uint64_t start = 0;
        if (ext == "exe") {
            if (file->Read(0, 2) != "MZ" || file->Read(end - 2, 2) != "lv") continue;
            end -= 6;
            start = UnsignedLE(*file, end, 4).value_or(0);
            if (start < 2 || start + 32 > end) continue;
        }
        if (file->Read(start, 2) != "vf") continue;
        const auto version = UnsignedLE(*file, start + 2, 4).value_or(0);
        const auto count = UnsignedLE(*file, start + 6, 4).value_or(0);
        if (version >= 100 && version <= 103 && count > 0 && count <= 1000000 &&
            count <= (end - start - 10) / 22) return true;
    }
    return false;
}

Result Inspect(const Files &files, const std::string &path) {
    Result result;
    result.root = files.FileExists(path) ? Parent(path) : path;
    if (result.root.empty() || !files.DirectoryExists(result.root)) {
        return result;
    }

    const auto &root = result.root;
    const auto names = FileNames(files, root);
    const auto tyrano = TyranoEntry(files, root);
    const auto renpy = RenpyDirectory(files, root);
    const auto hcb = HcbLaunchFile(files, root, path);
    const auto ini = Has(names, "system.ini") ? ReadText(files, Join(root, "system.ini")) : "";
    const bool pfs = HasExtension(names, "pfs");
    const bool artemis_boot = pfs && EndsWith(files.Lower(ValueAfter(files, ini, "boot")), ".iet");
    const auto godot_pack = GodotPackEntry(files, root, path);
    if (!godot_pack.empty()) {
        Match(result, "godot", "godot-resource-pack");
        result.launch_file = godot_pack;
        return result;
    }
    if (!tyrano.empty()) {
        Match(result, "tyranoscript", EndsWith(tyrano, ".asar") ?
              "tyranoscript-asar-project" : "tyranoscript-web-project");
        result.launch_file = tyrano;
    } else if (!renpy.empty()) {
        Match(result, "renpy", "renpy-game-directory");
        result.renpy_directory = renpy;
    } else if (auto data = UnityDirectory(files, root, path); !data.empty()) {
        Match(result, "unity", "unity-player-data");
        result.unity_directory = data;
    } else if (IsSystemNnnDirectory(files, root)) {
        Match(result, "systemnnn", "systemnnn-sys-spt");
    } else if (IsShiinaRioDirectory(files, root)) {
        Match(result, "shiinario", "shiinario-rio-ini-warc");
    } else if (IsN2Directory(files, root)) {
        Match(result, "n2system", "n2system-profile-or-npa");
    } else if (((Has(names, "system40.ini") || Has(names, "alicestart.ini")) && HasExtension(names, "ain")) ||
               (Has(names, "alicestart2.ini") && Has(names, "haru_c.ain")) ||
               (Has(names, "alicestart.chs") && Has(names, "chs.tbl") &&
                (HasExtension(names, "ain") || std::any_of(names.begin(), names.end(), [](const auto &name) {
                    return name != "alicestart.chs" && EndsWith(name, ".chs");
                })))) {
        Match(result, "xsystem4", "system4-ain-ini");
    } else if (Has(names, "adisk.ald") || std::any_of(names.begin(), names.end(), [](const auto &name) {
                   return EndsWith(name, "sa.ald");
               })) {
        Match(result, "xsystem35", "system35-scenario-ald");
    } else if ((Has(names, "adisk.dat") || Has(names, "gdisk.dat") ||
                Has(names, "agame.dat") || Has(names, "adisk.pat")) &&
               (Has(names, "acg.dat") || Has(names, "gcg.dat"))) {
        Match(result, "system3", "system3-dat");
    } else if (IsCmvs(files, root)) {
        Match(result, "cmvs", "cmvs-ps2a-cpz");
    } else if (Has(names, "exhibit.ini") &&
               (HasExtension(names, "rld") || HasExtension(FileNames(files, Join(root, "rld")), "rld"))) {
        Match(result, "exhibit", "exhibit-ini-rld");
    } else if (!hcb.empty()) {
        Match(result, "rfvp", "fvp-hcb");
        result.launch_file = hcb;
    } else if (Has(names, "0.txt") || Has(names, "00.txt") || Has(names, "nscr_sec.dat") ||
               Has(names, "nscript.___") || Has(names, "nscript.dat") ||
               std::any_of(names.begin(), names.end(), [](const auto &name) { return StartsWith(name, "onscript.nt"); })) {
        Match(result, "onscripter", "onscript-marker");
    } else if (IsCatSystem(names)) {
        Match(result, "catsystem2", "catsystem2-marker");
    } else if (Has(names, "yu-ris.exe") || files.FileExists(Join(root, "data/script/system_start.yst")) ||
               files.FileExists(Join(root, "data/script/system_start.txt")) || IsCompiledYuris(files, root, names)) {
        Match(result, "yuris", "yuris-marker");
        if (Has(names, "yu-ris.exe")) {
            result.launch_file = "yu-ris.exe";
        }
    } else if (Has(names, "system.ini") && (files.Lower(ini).find("artemis") != std::string::npos || artemis_boot)) {
        Match(result, "artemis", "artemis-system-ini");
        if (artemis_boot) {
            result.signals.emplace_back("artemis-pfs-boot");
        }
    } else if (pfs && (!HasExtension(names, "xp3") || HasOnlyVirtualXp3Files(files, root))) {
        Match(result, "artemis", "artemis-pfs-archive");
    } else if (Has(names, "gameexe.ini") || Has(names, "gameexe.dat") || Has(names, "scene.pck") ||
               Has(names, "gameexezh.dat") || Has(names, "scenezh.pck")) {
        Match(result, "siglus", "siglus-marker");
    } else if (Has(names, "script.mpk") && Has(names, "system.mpk") &&
               (Has(names, "bg1.mpk") || Has(names, "chara.mpk") || Has(names, "model.mpk"))) {
        Match(result, "mages", "mages-mpk-marker");
    } else if (IsLiveMakerDirectory(files, root)) {
        Match(result, "livemaker", "livemaker-vf");
    } else {
        Match(result, "kirikiri", "kirikiri-xp3-or-default");
        result.launch_file = KiriKiriLaunchFile(files, root, names);
    }

    // This also preserves the metadata signals stored in existing library entries.
    for (auto marker : {"README.md", "title.ini", "title.ks", "startup.tjs", "config.tjs"}) {
        if (files.FileExists(Join(root, marker))) {
            result.signals.emplace_back(std::string("content:") + marker);
        }
    }
    return result;
}

Result InspectFlash(const Files &files, const std::string &path) {
    Result result;
    result.engine.clear();
    if (files.Lower(Extension(path)) == "swf" && files.FileExists(path)) {
        Match(result, "flash", "flash-swf-extension");
        result.root = Parent(path);
        result.launch_file = std::string(FileName(path));
    }
    return result;
}

void ApplyProviderProbes(Result &result, const std::string &root, const ProviderProbe &probe) {
    if (result.engine == "kirikiri" || result.engine == "n2system") {
        const auto score = probe("luca", root.c_str());
        if (score >= 980) {
            const auto old_signal = result.engine == "n2system" ? "n2system-profile-or-npa" : "kirikiri-xp3-or-default";
            auto marker = std::find(result.signals.begin(), result.signals.end(), old_signal);
            if (marker == result.signals.end()) result.signals.emplace_back("luca-script-index");
            else *marker = "luca-script-index";
            result.engine = "luca";
            result.launch_file.clear();
            result.provider_score = score;
            return;
        }
    }
    const auto qlie_score = probe("qlie", root.c_str());
    if (qlie_score >= 950) {
        result.engine = "qlie";
        result.provider_score = qlie_score;
        return;
    }
    // Gameexe.ini is shared with Siglus, so allow the legacy providers to
    // identify the scenario format before accepting that fallback.
    if (result.engine == "siglus" || result.engine == "kirikiri") {
        for (const char *engine : {"avg32", "reallive", "uk2"}) {
            const auto score = probe(engine, root.c_str());
            if (score > 0) {
                const auto old_signal = result.engine == "siglus" ? "siglus-marker" : "kirikiri-xp3-or-default";
                result.signals.erase(std::remove(result.signals.begin(), result.signals.end(), old_signal),
                                     result.signals.end());
                Match(result, engine, "visualarts-scenario");
                result.launch_file.clear();
                result.provider_score = score;
                return;
            }
        }
    }
    if (result.engine != "kirikiri") {
        return;
    }
    // Preserve the Godot fallback order and thresholds, independently of the
    // engine API's auto dispatch order.
    constexpr std::pair<const char *, int32_t> order[] = {
        {"exhibit", 1}, {"systemc", 1}, {"kaguya", 90}, {"majiro", 90},
        {"silky", 90}, {"nekosdk", 90}, {"csystem", 90}, {"malie", 90}, {"eagls", 90},
        {"ats", 90}, {"tmrhiro", 90},
        {"escude", 90}, {"entisgls", 90},
        {"shiinario", 90}, {"advhd", 90}, {"bgi", 90}, {"yuris", 1}, {"catsystem2", 1},
        {"nexas", 100}, {"softpal", 1}, {"minori", 1}, {"wa2", 1}, {"mages", 1}, {"n2system", 1},
    };
    for (const auto &[engine, minimum] : order) {
        const auto score = probe(engine, root.c_str());
        if (score >= minimum) {
            result.engine = engine;
            result.provider_score = score;
            return;
        }
    }
    if (qlie_score >= 700) {
        result.engine = "qlie";
        result.provider_score = qlie_score;
    }
}

void ApplyProviderProbes(Result &result, const std::string &root) {
    ApplyProviderProbes(result, root, engine_probe_runtime_provider);
}

Result DetectGame(const std::string &path) {
    auto result = Inspect(DiskFiles(), path);
    ApplyProviderProbes(result, result.root);
    return result;
}

} // namespace aether::game_detection
