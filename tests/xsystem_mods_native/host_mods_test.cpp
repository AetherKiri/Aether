#include "aether/native_host/xsystem_mods.h"

#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>

namespace fs = std::filesystem;
using Json = nlohmann::json;

namespace {
void Expect(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

Json Run(const fs::path &game, const char *runtime, const char *operation, const std::string &argument = {}) {
    std::unique_ptr<char, decltype(&aether_xsystem_mods_free)> report(
        aether_xsystem_mods_run(game.u8string().c_str(), runtime, operation, argument.c_str()),
        aether_xsystem_mods_free);
    Expect(report != nullptr, "native host returned a JSON report");
    return Json::parse(report.get());
}

std::string Contents(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), {}};
}

void Exercise(const fs::path &temp, const std::string &runtime) {
    const auto game = temp / fs::u8path(u8"アリス🃏");
    const auto other = temp / "other";
    const auto mod = temp / fs::u8path(u8"翻訳🃏");
    const auto store = game / ".aether-mods";
    const bool system4 = runtime == "xsystem4";
    const char *asset = system4 ? "Game.ain" : "Adisk.ald";
    const char *wrong_runtime = system4 ? "xsystem35" : "xsystem4";
    for (const auto &path : {game, mod, other}) fs::create_directory(path);
    if (system4) std::ofstream(game / "System40.ini") << "SaveFolder = savedata\n";
    std::ofstream(game / asset) << "original";
    std::ofstream(mod / asset) << "overlay";

    Expect(aether_xsystem_mods_available(game.u8string().c_str(), runtime.c_str()), "eligible game");
    Expect(aether_xsystem_mods_available((game / ".").u8string().c_str(), nullptr), "canonical game");
    Expect(!aether_xsystem_mods_available(game.u8string().c_str(), wrong_runtime), "mismatched runtime");
    Expect(!aether_xsystem_mods_available((game / asset).u8string().c_str(), runtime.c_str()), "directory required");
    Expect(Run(other, runtime.c_str(), "install", mod.u8string())["error"] == "invalid_game", "reject unrelated directory");
    Expect(Run(game.filename(), runtime.c_str(), "list")["error"] == "invalid_game", "reject relative directory");
    Expect(Run(game, runtime.c_str(), "rename")["error"] == "invalid_operation", "reject unknown operation");
    Expect(!fs::exists(other / ".aether-mods") && !fs::exists(store), "rejected requests leave files alone");
#ifndef _WIN32
    const auto symlink = temp / "link";
    fs::create_directory_symlink(game, symlink);
    Expect(Run(symlink / ".", runtime.c_str(), "list")["error"] == "invalid_game", "reject symlink game");
#endif
    const auto clean = Run(game, runtime.c_str(), "list");
    Expect(clean["ok"] == true && clean["mods"].empty() && !fs::exists(store), "clean list stays read-only");
    const auto install = Run(game, runtime.c_str(), "install", mod.u8string());
    Expect(install["ok"] == true && Contents(game / asset) == "overlay", "install overlay");
    const auto installed = Run(game, runtime.c_str(), "list")["mods"];
    Expect(installed.size() == 1 && installed.front()["name"] == mod.filename().u8string(), "list installed mod");
    Expect(fs::exists(store / "manifest.json"), "use the existing Godot manifest");

    const auto previous = Json::parse(Contents(store / "manifest.json"));
    fs::create_directory(store / "rollback");
    std::ofstream(store / "rollback" / asset) << "overlay";
    std::ofstream(store / "pending.json") << Json{{"previous", previous}, {"files", {{asset, true}}}};
    std::ofstream(game / asset) << "interrupted transaction";
    const auto recovered = Run(game, runtime.c_str(), "list");
    Expect(recovered["ok"] == true && recovered["mods"] == installed &&
        Contents(game / asset) == "overlay" && !fs::exists(store / "pending.json"), "recover the existing journal");

    Expect(Run(game, runtime.c_str(), "uninstall", "../bad")["error"] == "invalid_mod", "validate mod ID");
    const auto result = Run(game, runtime.c_str(), "uninstall", installed.front()["id"]);
    Expect(result["ok"] == true && result["mods"].empty() && Contents(game / asset) == "original", "uninstall overlay");
}
}

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    const auto temp = fs::temp_directory_path() / ("aether-host-mod-test-" + std::to_string(
        std::chrono::steady_clock::now().time_since_epoch().count()));
    int status = 0;
    try {
        fs::create_directory(temp);
        Exercise(temp, argv[1]);
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        status = 1;
    }
    std::error_code cleanup;
    fs::remove_all(temp, cleanup);
    return status;
}
