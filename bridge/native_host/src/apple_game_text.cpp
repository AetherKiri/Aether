#include "aether/native_host/apple_game_text.h"

#include "AetherGameTextSettings.h"
#include "archive_publish.h"
#include "save_hash.h"
#include "staged_game_file.h"

#include <CoreGraphics/CoreGraphics.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <cerrno>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <stdexcept>

namespace aether::native_host {
namespace {

namespace fs = std::filesystem;
using Json = nlohmann::json;
constexpr auto kConfigName = "aether_config.json";
constexpr auto kMaximumFontSize = 32u * 1024u * 1024u;

std::string Fail(const char *code) {
    return Json{{"error", code}}.dump();
}

bool ValidFont(std::string_view data) {
    if (data.size() < 12) return false;
    const auto signature = data.substr(0, 4);
    if (signature != std::string_view("\0\x01\0\0", 4) &&
        signature != "OTTO" && signature != "true") return false;
    const auto provider = CGDataProviderCreateWithData(nullptr, data.data(), data.size(), nullptr);
    if (!provider) return false;
    const auto font = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!font) return false;
    const bool valid = CGFontGetNumberOfGlyphs(font) != 0;
    CGFontRelease(font);
    return valid;
}

bool EnsureDirectory(const fs::path &directory) {
    std::error_code error;
    fs::create_directory(directory, error);
    if (error && error != std::errc::file_exists) return false;
    const auto status = fs::symlink_status(directory, error);
    return !error && fs::is_directory(status);
}

// Repeated imports resolve to the same portable path. Never replace an existing
// file, or follow links in the game's font directory.
bool PublishFont(const fs::path &file, std::string_view bytes, bool &created) {
    const auto directory = file.parent_path();
    StagedGameFile staged(directory);
    if (!staged.Write(bytes)) return false;
    if (aether_archive_rename_exclusive(AT_FDCWD, staged.file().c_str(), AT_FDCWD, file.c_str()) == 0) {
        created = true;
        return true;
    }
    if (errno != EEXIST) return false;
    std::error_code error;
    const auto status = fs::symlink_status(file, error);
    if (error || !fs::is_regular_file(status) || fs::file_size(file, error) != bytes.size() || error) return false;
    std::ifstream existing(file, std::ios::binary);
    return existing && std::equal(bytes.begin(), bytes.end(), std::istreambuf_iterator<char>(existing), {});
}

std::string FontData(const fs::path &source) {
    std::error_code error;
    const auto size = fs::file_size(source, error);
    if (error || size < 12 || size > kMaximumFontSize || !fs::is_regular_file(source, error) || error) return {};
    std::ifstream file(source, std::ios::binary);
    std::string bytes(size, '\0');
    if (!file.read(bytes.data(), static_cast<std::streamsize>(size)) || !ValidFont(bytes)) return {};
    return bytes;
}

bool IsFontFile(const fs::path &path) {
    auto extension = path.extension().u8string();
    std::transform(extension.begin(), extension.end(), extension.begin(),
        [](unsigned char ch) { return ch >= 'A' && ch <= 'Z' ? ch + ('a' - 'A') : ch; });
    return extension == ".ttf" || extension == ".otf";
}

bool IsPortableFontPath(const std::string &name) {
    if (name.empty()) return true;
    const auto relative = fs::u8path(name);
    if (relative.is_absolute() || name.find_first_of(":\\") != name.npos ||
        name.find('\0') != name.npos || !IsFontFile(relative)) return false;
    return std::find(relative.begin(), relative.end(), fs::path("..")) == relative.end();
}

bool FontAvailable(const fs::path &root, const std::string &relative) {
    if (relative.empty()) return true;
    auto file = root;
    std::error_code error;
    for (const auto &part : fs::u8path(relative)) {
        file /= part;
        if (fs::is_symlink(fs::symlink_status(file, error)) || error) return false;
    }
    const auto size = fs::file_size(file, error);
    return !error && size >= 12 && size <= kMaximumFontSize && fs::is_regular_file(file, error) && !error;
}

} // namespace

std::string AppleGameText(const std::string &path, std::string_view action, const std::string &value) {
    try {
        auto root = fs::canonical(fs::u8path(path));
        if (fs::is_regular_file(root)) root = root.parent_path();
        if (!fs::is_directory(root)) return Fail("text_file_access");
        const auto config = root / kConfigName;
        auto document = Json::object();
        std::error_code file_error;
        const auto status = fs::symlink_status(config, file_error);
        if (file_error && file_error != std::errc::no_such_file_or_directory) return Fail("text_file_access");
        if (fs::exists(status)) {
            if (!fs::is_regular_file(status) || fs::file_size(config) > 1024u * 1024u)
                return Fail("text_config_invalid");
            std::ifstream file(config);
            document = Json::parse(file, nullptr, false);
        }
        if (!document.is_object() || (document.contains("rendering") && !document["rendering"].is_object()) ||
            (document.contains("text") && !document["text"].is_object())) return Fail("text_config_invalid");
        auto text = document.value("text", Json::object());
        if (!text.value("encoding", Json("")).is_string() || !text.value("font_file", Json("")).is_string())
            return Fail("text_config_invalid");

        const auto encodings = aether::text::GameTextSettings::Encodings("onscripter");
        std::string encoding = text.value("encoding", std::string{});
        std::string font = text.value("font_file", std::string{});
        if (!IsPortableFontPath(font) || std::find(encodings.begin(), encodings.end(), encoding) == encodings.end())
            return Fail("text_config_invalid");
        bool available = FontAvailable(root, font);
        if (action == "gameFontPreview") {
            if (font.empty() || !available) return Fail("text_font_missing");
            return Json{{"path", (root / fs::u8path(font)).u8string()}}.dump();
        }
        if (action != "gameTextSettings") {
            fs::path imported;
            std::string bytes;
            if (action == "setGameEncoding") {
                if (!available) return Fail("text_font_missing");
                if (std::find(encodings.begin(), encodings.end(), value) == encodings.end())
                    return Fail("text_encoding_unsupported");
                encoding = value;
            } else if (action == "resetGameFont") {
                font.clear();
                available = true;
            } else if (action == "importGameFont") {
                const auto source = fs::u8path(value);
                if (!source.is_absolute() || !IsPortableFontPath(source.filename().u8string()))
                    return Fail("text_font_invalid");
                bytes = FontData(source);
                if (bytes.empty()) return Fail("text_font_invalid");
                const auto digest = SaveDigest(bytes);
                if (digest.empty()) return Fail("text_file_access");
                const auto fonts = root / "aether_fonts";
                const auto folder = fonts / digest;
                if (!EnsureDirectory(fonts) || !EnsureDirectory(folder)) return Fail("text_file_access");
                imported = folder / source.filename();
                font = imported.lexically_relative(root).generic_u8string();
                available = true;
            } else {
                return Fail("text_settings_unavailable");
            }
            text["encoding"] = encoding;
            text["font_file"] = font;
            document["text"] = text;
            StagedGameFile staged(root);
            if (!staged.Write(document.dump(2) + "\n")) return Fail("text_file_access");
            bool created = false;
            if (!imported.empty() && !PublishFont(imported, bytes, created)) return Fail("text_file_access");
            std::error_code error;
            fs::rename(staged.file(), config, error);
            if (error) {
                if (created) fs::remove(imported, error);
                return Fail("text_file_access");
            }
        }
        return Json{{"encoding", encoding}, {"fontName", fs::u8path(font).filename().u8string()},
                    {"fontAvailable", available}, {"encodings", encodings}}.dump();
    } catch (...) {
        return Fail("text_file_access");
    }
}

} // namespace aether::native_host
