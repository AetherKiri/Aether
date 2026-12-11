#include "aether/native_host/game_text.h"
#include "AetherGameTextSettings.h"

#include <nlohmann/json.hpp>

#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>
#include <thread>
#include <unistd.h>

namespace {
namespace fs = std::filesystem;
using Json = nlohmann::json;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

struct Fixture {
    fs::path root = fs::temp_directory_path() / ("aether-game-text-" + std::to_string(getpid()));

    Fixture() { Check(fs::create_directory(root), "create scratch directory"); }
    ~Fixture() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

Json Text(const fs::path &path, const std::string &runtime, std::string_view action,
          const std::string &value = {}) {
    return Json::parse(aether::native_host::GameText(path.u8string(), runtime, action, value));
}
}

int main() {
    try {
        const Fixture fixture;
        const auto config = fixture.root / "aether_config.json";
        const auto entry = fixture.root / "ADVHD.exe";
        const auto font = fixture.root / u8"文字.otf";
        std::ofstream(entry) << "fixture";
        std::ofstream(font, std::ios::binary) << "OTTOfixture!";
        std::ofstream(config) << R"({"rendering":{"filter":"linear"},"text":{"unknown":42}})";

        const auto unavailable = Text(fixture.root / "missing", "cmvs", "gameTextSettings");
        Check(unavailable.at("encodings").empty() && unavailable.at("supportsFont") == false,
            "unsupported runtime has no options and opens no file");
        const auto advhd = Text(entry, "advhd", "gameTextSettings");
        Check(advhd.at("supportsFont") == true &&
            advhd.at("encodings") == aether::text::GameTextSettings::Encodings("advhd"),
            "ADVHD advertises the launcher's engine encoding table");

        Json saved_encoding;
        Json saved_font;
        std::thread encoding_writer([&] { saved_encoding = Text(entry, "advhd", "setGameEncoding", "GB18030"); });
        std::thread font_writer([&] { saved_font = Text(entry, "advhd", "importGameFont", font.u8string()); });
        encoding_writer.join();
        font_writer.join();
        Check(saved_encoding.value("encoding", "") == "GB18030", "persist ADVHD encoding");
        Check(saved_font.value("fontName", "") == font.filename().u8string(), "store original Unicode filename");
        const auto loaded = aether::text::GameTextSettings::Load(fixture.root, "advhd");
        Check(loaded.encoding == "GB18030" && fs::is_regular_file(loaded.font),
            "production loader observes both concurrent writes");
        Check(Text(entry, "advhd", "gameFontPreview").at("path") == loaded.font.u8string(),
            "preview points to the exact file used on launch");
        Check(Text(entry, "advhd", "importGameFont", font.u8string()).at("fontName") == font.filename().u8string(),
            "same bytes can be imported repeatedly");

        Check(Text(entry, "advhd", "resetGameFont").at("fontName") == "" && fs::exists(loaded.font),
            "reset clears the preference and retains imported bytes");
        const auto document = Json::parse(std::ifstream(config));
        Check(document["rendering"]["filter"] == "linear" && document["text"]["unknown"] == 42 &&
            document["text"]["encoding"] == "GB18030", "independent edits preserve other preferences");
        Check(Text(entry, "onscripter", "gameTextSettings").at("error") == "text_config_invalid",
            "ONS still rejects unsupported saved encodings");

        Check(Text(fixture.root, "kaguya", "gameTextSettings").at("supportsFont") == false &&
            Text(fixture.root, "kaguya", "importGameFont", font.u8string()).at("error") == "text_settings_unavailable",
            "KaGuYa keeps its engine font selection");
        std::ofstream(config) << R"({"text":{"font_file":"missing.ttf"}})";
        const auto entis = Text(fixture.root, "entisgls", "gameTextSettings");
        Check(entis.at("encodings") == Json::array({""}) && entis.at("supportsFont") == true &&
            entis.at("fontAvailable") == false &&
            Text(fixture.root, "entisgls", "setGameEncoding", "").at("error") == "text_encoding_unsupported",
            "EntisGLS offers font recovery with its native Unicode decoding");
        std::ofstream(config) << R"({"text":{"custom":"keep"}})";
        Check(Text(fixture.root, "yuris", "importLegacyEncoding", "BIG5").at("legacyEncoding") == "BIG5" &&
            Json::parse(std::ifstream(config))["text"]["custom"] == "keep",
            "adoption seeds only the real encoding fallback");
        Check(Text(fixture.root, "yuris", "importLegacyEncoding", "GBK").at("legacyEncoding") == "BIG5",
            "repeat imports never replace the existing fallback");
        const auto legacy = Text(fixture.root, "yuris", "gameTextSettings");
        Check(legacy.at("legacyEncoding") == "BIG5" && legacy.at("encoding") == "",
            "Flutter can distinguish an inherited legacy choice from an explicit default");
        const auto font_only = Text(fixture.root, "yuris", "importGameFont", font.u8string());
        Check(font_only.at("legacyEncoding") == "BIG5" &&
            aether::text::GameTextSettings::LoadPortableLegacyEncoding(fixture.root, "yuris") == "BIG5",
            "a font change must retain the legacy encoding fallback");
        const auto automatic = Text(fixture.root, "yuris", "setGameEncoding", "");
        Check(automatic.at("legacyEncoding") == "" &&
            aether::text::GameTextSettings::LoadPortableLegacyEncoding(fixture.root, "yuris").empty(),
            "explicit reset suppresses the old encoding");
        Check(Text(fixture.root, "yuris", "importLegacyEncoding", "CP932").at("legacyEncoding") == "" &&
            Json::parse(std::ifstream(config))["text"]["legacy_encoding"] == "BIG5",
            "explicit automatic stays authoritative after a repeat import");
        std::ofstream(config) << "{";
        Check(Text(entry, "advhd", "setGameEncoding", "CP932").at("error") == "text_config_invalid" &&
            fs::file_size(config) == 1, "malformed JSON is retained on save");
        const auto read_only_game = fixture.root / "external" / "Game";
        const auto app_storage = fixture.root / "app-data";
        const auto protected_config = read_only_game / "aether_config.json";
        const std::string original_config = R"({"text":{"notes":"original"}})";
        fs::create_directories(read_only_game);
        std::ofstream(protected_config) << original_config;
        const auto transfer = R"({"format":"aether.game-text","version":1,"runtime":"systemc","text":{"legacy_encoding":"GBK"}})";
        const auto in_library = [&](std::string_view action, const std::string &value = {}) {
            return Json::parse(aether::native_host::GameTextInLibrary(
                read_only_game.u8string(), "systemc", action, value, app_storage));
        };
        Check(in_library("gameTextSettings").at("canImportLegacyTransfer") == true, "offer legacy import");
        Check(in_library("importGameTextTransfer", R"({"format":"aether.game-text","version":1,"runtime":"rfvp","text":{"legacy_encoding":"GBK"}})")
            .at("error") == "text_transfer_invalid", "reject a transfer for a different engine");
        Check(in_library("importGameTextTransfer", std::string(4097, 'x')).at("error") == "text_transfer_invalid",
            "reject oversized records before decoding");
        fs::permissions(read_only_game, fs::perms::owner_read | fs::perms::owner_exec);
        const auto imported_transfer = in_library("importGameTextTransfer", transfer);
        const auto duplicate_transfer = in_library("importGameTextTransfer", transfer);
        const auto first_choice = aether::native_host::ReadGameTextFallback(app_storage, read_only_game, "systemc");
        const auto second_folder = fixture.root / "other" / "Game";
        fs::create_directories(second_folder);
        const auto sibling_choice = aether::native_host::ReadGameTextFallback(app_storage, second_folder, "systemc");
        const auto cleared_transfer = in_library("clearGameTextTransfer");
        const auto original_bytes = std::ifstream(protected_config);
        Check(original_bytes.good(), "read the protected configuration");
        fs::permissions(read_only_game, fs::perms::owner_all);
        Check(imported_transfer.at("hasLegacyTransfer") == true && first_choice == "GBK" && sibling_choice.empty(),
            "read-only transfer stores an independent choice scoped to the selected game and engine");
        Check(duplicate_transfer.at("error") == "text_transfer_exists", "duplicate never overwrites the current fallback");
        Check(cleared_transfer.at("legacyEncoding") == "" &&
            aether::native_host::ReadGameTextFallback(app_storage, read_only_game, "systemc").empty(),
            "automatic can clear app data without writing the selected folder");
        std::ifstream original_stream(protected_config);
        Check(std::string(std::istreambuf_iterator<char>(original_stream), {}) == original_config,
            "transfer and reset preserve original file bytes");
        std::ofstream(protected_config) << R"({"text":{"encoding":""}})";
        Check(in_library("importGameTextTransfer", transfer).at("error") == "text_transfer_exists" &&
            in_library("gameTextSettings").at("canImportLegacyTransfer") == false,
            "explicit automatic remains authoritative over an import");

        std::cout << "Native game text contract passed\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
