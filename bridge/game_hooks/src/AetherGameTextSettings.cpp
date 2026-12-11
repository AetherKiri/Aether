#include "AetherGameTextSettings.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <fstream>
#include <stdexcept>
#include <vector>

namespace aether::text {
namespace {
namespace fs = std::filesystem;

bool IsFontExtension(const fs::path& path) {
    auto extension = path.extension().string();
    std::transform(extension.begin(), extension.end(), extension.begin(),
        [](unsigned char c) { return c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c; });
    return extension == ".ttf" || extension == ".otf";
}

fs::path ResolveMajiroFont(const fs::path& root, const fs::path& relative) {
    auto font = root;
    std::error_code error;
    for(const auto& part : relative) {
        font /= part;
        if(fs::is_symlink(fs::symlink_status(font, error)) || error) return {};
    }
    if(!fs::is_regular_file(font, error) || error) return {};
    const auto size = fs::file_size(font, error);
    return !error && size > 0 && size <= 32u * 1024u * 1024u ? font : fs::path{};
}
}

std::vector<std::string> GameTextSettings::Encodings(const std::string& engine) {
    const std::vector<std::string> engines = {"onscripter", "yuris", "systemc", "majiro", "kaguya",
        "rfvp", "bgi", "advhd", "escude", "softpal", "catsystem2", "entisgls"};
    if(std::find(engines.begin(), engines.end(), engine) == engines.end()) return {};
    if(engine == "entisgls") return {""};
    if(engine == "onscripter" || engine == "rfvp") return {"", "CP932", "GBK", "BIG5", "CP949", "UTF-8"};
    return {"", "CP932", "GBK", "GB18030", "BIG5", "CP949", "UTF-8"};
}

std::string GameTextSettings::ScriptEncodingOverride(const std::string& engine, std::string_view value) {
    if(engine != "systemc" && engine != "yuris") return {};
    while(!value.empty() && static_cast<unsigned char>(value.front()) <= ' ') value.remove_prefix(1);
    while(!value.empty() && static_cast<unsigned char>(value.back()) <= ' ') value.remove_suffix(1);
    std::string encoding(value);
    std::transform(encoding.begin(), encoding.end(), encoding.begin(),
        [](unsigned char c) { return c >= 'a' && c <= 'z' ? c - ('a' - 'A') : c; });
    if(engine == "yuris") {
        std::replace(encoding.begin(), encoding.end(), '_', '-');
        if(encoding == "SJIS" || encoding == "SHIFT-JIS" || encoding == "SHIFTJIS") return "CP932";
        if(encoding == "CP936") return "GBK";
        if(encoding == "BIG-5" || encoding == "CP950") return "BIG5";
        if(encoding == "UHC" || encoding == "WINDOWS-949") return "CP949";
        if(encoding == "UTF8") return "UTF-8";
    }
    if(encoding == "AUTO") return encoding;
    const auto encodings = Encodings(engine);
    return std::find(encodings.begin(), encodings.end(), encoding) != encodings.end() ? encoding : std::string{};
}

std::string GameTextSettings::PortableLegacyEncoding(const std::string& engine, std::string_view value) {
    if(engine != "yuris" && engine != "systemc" && engine != "rfvp") return {};
    const auto encodings = Encodings(engine);
    return std::find(encodings.begin(), encodings.end(), value) != encodings.end() ? std::string(value) : std::string{};
}

GameTextSettings GameTextSettings::Load(const std::filesystem::path& directory,
                                       const std::string& engine) {
    return LoadSettings(directory, engine, nullptr, nullptr);
}

std::string GameTextSettings::LoadPortableLegacyEncoding(const std::filesystem::path& directory,
                                                         const std::string& engine) {
    bool saved_encoding = false;
    return LoadPortableLegacyEncoding(directory, engine, saved_encoding);
}

std::string GameTextSettings::LoadPortableLegacyEncoding(const std::filesystem::path& directory,
                                                         const std::string& engine, bool& saved_encoding) {
    std::string encoding;
    saved_encoding = false;
    LoadSettings(directory, engine, &encoding, &saved_encoding);
    return encoding;
}

GameTextSettings GameTextSettings::LoadSettings(const std::filesystem::path& directory,
                                               const std::string& engine, std::string* legacy_encoding,
                                               bool* saved_encoding) {
    const auto encodings = Encodings(engine);
    GameTextSettings result;
    if(encodings.empty()) return result;
    const auto root = std::filesystem::canonical(directory);
    const auto path = root / "aether_config.json";
    if(!std::filesystem::exists(path)) return result;
    try {
        if(std::filesystem::file_size(path) > 1024 * 1024)
            throw std::runtime_error("configuration exceeds 1 MiB");
        std::ifstream stream(path);
        const auto document = nlohmann::json::parse(stream);
        if(!document.is_object()) throw std::runtime_error("expected an object");
        if(!document.contains("text")) return result;
        const auto& text = document.at("text");
        if(!text.is_object()) throw std::runtime_error("text must be an object");
        result.encoding = text.value("encoding", std::string{});
        if(std::find(encodings.begin(), encodings.end(), result.encoding) == encodings.end())
            throw std::runtime_error("unsupported text encoding for " + engine + ": " + result.encoding);
        if(saved_encoding) *saved_encoding = text.contains("encoding") || text.contains("legacy_encoding");
        if(legacy_encoding && !text.contains("encoding")) {
            const auto legacy = text.find("legacy_encoding");
            if(legacy != text.end() && legacy->is_string())
                *legacy_encoding = PortableLegacyEncoding(engine, legacy->get_ref<const std::string&>());
        }
        // KaGuYa resolves its edition font in the provider.
        if(engine == "kaguya") return result;
        auto name = text.value("font_file", std::string{});
        if(!name.empty()) {
            const bool majiro = engine == "majiro";
            if(majiro && name.find('\\') != std::string::npos)
                throw std::runtime_error("font_file must use forward slashes");
            std::replace(name.begin(), name.end(), '\\', '/');
            const auto relative = std::filesystem::u8path(name);
            if(relative.is_absolute() || name.find(':') != std::string::npos ||
               name.find('\0') != std::string::npos)
                throw std::runtime_error("font_file must be relative to the game");
            for(const auto& part : relative)
                if(part == "..") throw std::runtime_error("font_file escapes the game");
            if(majiro) {
                if(!IsFontExtension(relative)) throw std::runtime_error("font_file must be a TTF/OTF file");
                // The Godot launch path retains encoding when the font is unavailable.
                result.font = ResolveMajiroFont(root, relative);
                return result;
            }
            result.font = std::filesystem::canonical(root / relative);
            for(const auto& part : result.font.lexically_relative(root))
                if(part == "..") throw std::runtime_error("font symlink escapes the game");
            if(!IsFontExtension(result.font) ||
               !std::filesystem::is_regular_file(result.font) ||
               std::filesystem::file_size(result.font) == 0 ||
               std::filesystem::file_size(result.font) > 32u * 1024u * 1024u)
                throw std::runtime_error("font_file must be a nonempty TTF/OTF file up to 32 MiB");
        }
        return result;
    } catch(const std::exception& error) {
        throw std::runtime_error(std::string("aether_config.json: ") + error.what());
    }
}
} // namespace aether::text
