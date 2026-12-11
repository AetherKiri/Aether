#include "aether/native_host/game_text.h"

#include "AetherGameTextSettings.h"
#include "archive_publish.h"
#include "save_hash.h"
#include "staged_game_file.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cerrno>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>

namespace aether::native_host {
namespace {

namespace fs = std::filesystem;
using Json = nlohmann::json;
constexpr auto kConfigName = "aether_config.json";
constexpr auto kMaximumFontSize = 32u * 1024u * 1024u;
constexpr auto kMaximumConfigSize = 1024u * 1024u;
constexpr auto kMaximumTransferSize = 4096u;

std::string Fail(const char *code) {
    return Json{{"error", code}}.dump();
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

std::string FontData(const fs::path &source, bool (*validate_font)(std::string_view)) {
    std::error_code error;
    const auto size = fs::file_size(source, error);
    if (error || size < 12 || size > kMaximumFontSize || !fs::is_regular_file(source, error) || error) return {};
    std::ifstream file(source, std::ios::binary);
    std::string bytes(size, '\0');
    if (!file.read(bytes.data(), static_cast<std::streamsize>(size))) return {};
    const std::string_view signature(bytes.data(), 4);
    if (signature != std::string_view("\0\x01\0\0", 4) &&
        signature != "OTTO" && signature != "true") return {};
    if (validate_font && !validate_font(bytes)) return {};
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

bool SupportsLegacyTransfer(const std::string &runtime) {
    return runtime == "systemc" || runtime == "yuris" || runtime == "rfvp";
}

fs::path FallbackFile(const fs::path &storage, const fs::path &game, const std::string &runtime) {
    if (!storage.is_absolute() || !SupportsLegacyTransfer(runtime)) return {};
    const auto root = fs::weakly_canonical(storage);
    auto scope = root;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto support = root.parent_path();
    if (root.filename() == "Aether ONS Preview" && support.filename() == "Application Support" &&
        support.parent_path().filename() == "Library") {
        scope = support.parent_path().parent_path();
    }
#endif
    const auto canonical_game = fs::canonical(game);
    const auto relative = canonical_game.lexically_relative(scope);
    // Container UUIDs can change after an app upgrade. External folders retain their absolute identity.
    const auto identity = !relative.empty() && *relative.begin() != ".."
        ? "local:" + relative.generic_u8string() : "absolute:" + canonical_game.generic_u8string();
    const auto key = SaveDigest(runtime + '\n' + identity);
    if (key.empty()) return {};
    return root / "game-text-fallbacks" / key;
}

bool SaveFallback(const fs::path &file, std::string_view value) {
    if (file.empty()) return false;
    std::error_code error;
    fs::create_directories(file.parent_path().parent_path(), error);
    if (error || !EnsureDirectory(file.parent_path())) return false;
    const auto status = fs::symlink_status(file, error);
    if (error && error != std::errc::no_such_file_or_directory) return false;
    if (fs::exists(status) && !fs::is_regular_file(status)) return false;
    StagedGameFile staged(file.parent_path());
    if (!staged.Write(value)) return false;
    fs::rename(staged.file(), file, error);
    return !error;
}

std::string TransferEncoding(std::string_view value, const std::string &runtime) {
    if (value.empty() || value.size() > kMaximumTransferSize) return {};
    const auto record = Json::parse(value, nullptr, false);
    if (!record.is_object() || record.value("format", Json{}) != "aether.game-text" ||
        record.value("runtime", Json{}) != runtime || !record.contains("version") ||
        !record["version"].is_number_integer() || record["version"] != 1) return {};
    const auto text = record.find("text");
    if (text == record.end() || !text->is_object() || text->contains("encoding")) return {};
    const auto encoding = text->find("legacy_encoding");
    if (encoding == text->end() || !encoding->is_string()) return {};
    return aether::text::GameTextSettings::PortableLegacyEncoding(runtime, encoding->get_ref<const std::string &>());
}

} // namespace

std::string ReadGameTextFallback(const fs::path &storage, const fs::path &game, const std::string &runtime) {
    try {
        const auto file = FallbackFile(storage, game, runtime);
        if (file.empty()) return {};
        std::error_code error;
        if (!fs::is_directory(fs::symlink_status(file.parent_path(), error)) || error ||
            !fs::is_regular_file(fs::symlink_status(file, error)) || error) return {};
        std::ifstream input(file, std::ios::binary);
        char bytes[16];
        input.read(bytes, sizeof(bytes));
        if (!input.eof() || input.bad()) return {};
        return aether::text::GameTextSettings::PortableLegacyEncoding(runtime, {bytes, static_cast<size_t>(input.gcount())});
    } catch (...) {
        return {};
    }
}

std::string GameText(const std::string &path, const std::string &runtime,
                     std::string_view action, const std::string &value,
                     bool (*validate_font)(std::string_view)) {
    return GameTextInLibrary(path, runtime, action, value, {}, validate_font);
}

std::string GameTextInLibrary(const std::string &path, const std::string &runtime,
                              std::string_view action, const std::string &value,
                              const fs::path &storage, bool (*validate_font)(std::string_view)) {
    const auto encodings = aether::text::GameTextSettings::Encodings(runtime);
    const bool supports_font = !encodings.empty() && runtime != "kaguya";
    if (encodings.empty()) return Json{{"encodings", encodings}, {"supportsFont", false}}.dump();

    // Updating one field must preserve other game preferences from concurrent calls.
    static std::mutex document_mutex;
    const std::lock_guard lock(document_mutex);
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
            if (!fs::is_regular_file(status) || fs::file_size(config) > kMaximumConfigSize)
                return Fail("text_config_invalid");
            std::ifstream file(config);
            document = Json::parse(file, nullptr, false);
        }
        if (!document.is_object() || (document.contains("rendering") && !document["rendering"].is_object()) ||
            (document.contains("text") && !document["text"].is_object())) return Fail("text_config_invalid");
        auto text = document.value("text", Json::object());
        if (!text.value("encoding", Json("")).is_string() ||
            (supports_font && !text.value("font_file", Json("")).is_string())) return Fail("text_config_invalid");

        std::string encoding = text.value("encoding", std::string{});
        const auto legacy = text.find("legacy_encoding");
        std::string legacy_encoding;
        if (!text.contains("encoding") && legacy != text.end() && legacy->is_string()) {
            legacy_encoding = aether::text::GameTextSettings::PortableLegacyEncoding(
                runtime, legacy->get_ref<const std::string &>());
        }
        std::string font = supports_font ? text.value("font_file", std::string{}) : std::string{};
        if (runtime != "majiro") std::replace(font.begin(), font.end(), '\\', '/');
        if (!IsPortableFontPath(font) || std::find(encodings.begin(), encodings.end(), encoding) == encodings.end())
            return Fail("text_config_invalid");
        bool available = FontAvailable(root, font);
        if (action == "gameFontPreview") {
            if (!supports_font) return Fail("text_settings_unavailable");
            if (font.empty() || !available) return Fail("text_font_missing");
            return Json{{"path", (root / fs::u8path(font)).u8string()}}.dump();
        }
        const bool can_transfer = storage.is_absolute() && SupportsLegacyTransfer(runtime) &&
            !text.contains("encoding") && !text.contains("legacy_encoding");
        bool imported_transfer = false;
        if (can_transfer) {
            legacy_encoding = ReadGameTextFallback(storage, root, runtime);
            imported_transfer = !legacy_encoding.empty();
        }
        const bool transfer_action = action == "importGameTextTransfer" || action == "clearGameTextTransfer";
        if (transfer_action) {
            if (!can_transfer) return Fail("text_transfer_exists");
            if (action == "importGameTextTransfer") {
                if (imported_transfer) return Fail("text_transfer_exists");
                legacy_encoding = TransferEncoding(value, runtime);
                if (legacy_encoding.empty()) return Fail("text_transfer_invalid");
            } else {
                legacy_encoding.clear();
            }
            if (!SaveFallback(FallbackFile(storage, root, runtime), legacy_encoding)) return Fail("text_file_access");
            imported_transfer = !legacy_encoding.empty();
        }
        const bool importing_legacy = action == "importLegacyEncoding";
        const auto incoming_encoding = importing_legacy
            ? aether::text::GameTextSettings::PortableLegacyEncoding(runtime, value) : std::string{};
        const bool adopt_legacy = !incoming_encoding.empty() &&
            !text.contains("encoding") && !text.contains("legacy_encoding");
        if (!transfer_action && action != "gameTextSettings" && (!importing_legacy || adopt_legacy)) {
            fs::path imported;
            std::string bytes;
            if (adopt_legacy) {
                legacy_encoding = incoming_encoding;
                text["legacy_encoding"] = legacy_encoding;
            } else if (action == "setGameEncoding") {
                if (encodings.size() == 1 || std::find(encodings.begin(), encodings.end(), value) == encodings.end())
                    return Fail("text_encoding_unsupported");
                encoding = value;
            } else if (supports_font && action == "resetGameFont") {
                font.clear();
                available = true;
            } else if (supports_font && action == "importGameFont") {
                const auto source = fs::u8path(value);
                if (!source.is_absolute() || !IsPortableFontPath(source.filename().u8string()))
                    return Fail("text_font_invalid");
                bytes = FontData(source, validate_font);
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
            if (action == "setGameEncoding") {
                text["encoding"] = encoding;
                legacy_encoding.clear();
            } else if (!adopt_legacy) {
                text["font_file"] = font;
            }
            document["text"] = text;
            const auto encoded = document.dump(2) + "\n";
            if (encoded.size() > kMaximumConfigSize) return Fail("text_config_invalid");
            StagedGameFile staged(root);
            if (!staged.Write(encoded)) return Fail("text_file_access");
            bool created = false;
            if (!imported.empty() && !PublishFont(imported, bytes, created)) return Fail("text_file_access");
            std::error_code error;
            fs::rename(staged.file(), config, error);
            if (error) {
                if (created) fs::remove(imported, error);
                return Fail("text_file_access");
            }
        }
        const bool use_transfer = can_transfer && !text.contains("encoding") && !text.contains("legacy_encoding");
        return Json{{"encoding", encoding}, {"legacyEncoding", legacy_encoding}, {"fontName", fs::u8path(font).filename().u8string()},
                    {"fontAvailable", available}, {"encodings", encodings}, {"supportsFont", supports_font},
                    {"canImportLegacyTransfer", use_transfer && !imported_transfer},
                    {"hasLegacyTransfer", use_transfer && imported_transfer}}.dump();
    } catch (...) {
        return Fail("text_file_access");
    }
}

} // namespace aether::native_host
