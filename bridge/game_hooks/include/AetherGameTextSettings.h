#pragma once
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace aether::text {
// A fresh snapshot for one game. Empty values preserve the runtime's native
// configuration/translation defaults. Paths remain inside the game directory.
struct GameTextSettings {
    std::string encoding;
    std::filesystem::path font;
    static std::vector<std::string> Encodings(const std::string& engine);
    static std::string ScriptEncodingOverride(const std::string& engine, std::string_view value);
    static std::string PortableLegacyEncoding(const std::string& engine, std::string_view value);
    static GameTextSettings Load(const std::filesystem::path& root,
                                 const std::string& engine);
    // A separate lookup keeps a legacy value below Lua and environment overrides.
    static std::string LoadPortableLegacyEncoding(const std::filesystem::path& root,
                                                  const std::string& engine);

    static std::string LoadPortableLegacyEncoding(const std::filesystem::path& root,
                                                  const std::string& engine, bool& saved_encoding);

private:
    static GameTextSettings LoadSettings(const std::filesystem::path& root, const std::string& engine,
                                         std::string* legacy_encoding, bool* saved_encoding);
};
} // namespace aether::text
