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

GameTextSettings GameTextSettings::Load(const std::filesystem::path& directory,
                                       const std::string& engine) {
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
