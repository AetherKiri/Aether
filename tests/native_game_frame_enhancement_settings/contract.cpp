#include "game_frame_enhancement_settings.h"
#include "aether/native_host/game_render_settings.h"

#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

namespace {

namespace fs = std::filesystem;
using aether::native_host::GameFrameEnhancementSettings;
using aether::native_host::NormalizeGameFrameEnhancementSettings;
using aether::native_host::ReadGameFrameEnhancementSettings;
using aether::native_host::ReadGameRenderingConfig;
using aether::native_host::ResolveGameFrameEnhancementSettings;
using aether::native_host::FrameEnhancementCapabilitiesJson;
using nlohmann::json;

constexpr auto kKind = "frame_enhancement_kind";
constexpr auto kMode = "frame_enhancement_mode";
constexpr auto kChain = "frame_enhancement_custom_chain";
const std::vector<std::string> kDefaultChain{"anime4k_upscale_s", "bicubic", "anime4k_restore_soft_s"};

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

struct Scratch {
    const fs::path root = fs::temp_directory_path() / ("aether-enhancement-settings-" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));

    Scratch() { Check(fs::create_directory(root), "create the test directory"); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

void Write(const fs::path &path, std::string_view bytes) {
    std::ofstream file(path, std::ios::binary);
    file.write(bytes.data(), bytes.size());
    Check(file.good(), "write the test fixture");
}

bool IsInherited(const GameFrameEnhancementSettings &settings) {
    return settings.kind.empty() && settings.mode == "chain_soft" && settings.custom_chain == kDefaultChain;
}

void CheckNormalization() {
    Check(IsInherited(NormalizeGameFrameEnhancementSettings(json::object())), "missing fields use Godot defaults");
    for (const json &kind : {json(nullptr), json(3), json(""), json("none"), json("Preset"), json(" custom")}) {
        const auto settings = NormalizeGameFrameEnhancementSettings({{kKind, kind}, {kMode, "chain_light"}});
        Check(settings.kind.empty() && settings.mode == "chain_light", "invalid kind inherits independently of mode");
    }

    for (const auto *mode : {"chain_4k_max", "chain_lossless", "chain_ultra", "chain_detail",
                            "chain_balanced", "chain_soft", "chain_light", "chain_basic"}) {
        const auto settings = NormalizeGameFrameEnhancementSettings({{kKind, "preset"}, {kMode, mode}});
        Check(settings.kind == "preset" && settings.mode == mode, "all portable preset modes are recognized");
    }
    for (const json &mode : {json(nullptr), json(3), json(""), json("fsr1"), json("CHAIN_SOFT"), json(" chain_light")}) {
        const auto settings = NormalizeGameFrameEnhancementSettings({{kKind, "preset"}, {kMode, mode}});
        Check(settings.kind == "preset" && settings.mode == "chain_soft", "invalid preset mode uses chain_soft");
    }

    const std::vector<std::string> algorithms{
        "anime4k_upscale_s", "anime4k_upscale_l", "anime4k_upscale_vl",
        "anime4k_restore_s", "anime4k_restore_soft_s", "anime4k_restore_soft_m",
        "anime4k_restore_l", "anime4k_restore_vl", "fsr1_easu", "fsr1_rcas",
        "bicubic", "lanczos", "fxaa", "ravu_lite_r2", "cunny_2x4c", "nnedi3_nns16", "fsr1_easu",
    };
    for (const auto *kind : {"off", "custom"}) {
        const auto settings = NormalizeGameFrameEnhancementSettings({{kKind, kind}, {kChain, algorithms}});
        Check(settings.kind == kind && settings.custom_chain == algorithms,
              "order, duplicates and known dormant stages are preserved");
    }
    Check(NormalizeGameFrameEnhancementSettings({{kKind, "custom"}, {kChain, json::array()}}).custom_chain.empty(),
          "explicit empty chain remains empty");

    const std::vector<std::string> max_chain(32, "fxaa");
    Check(NormalizeGameFrameEnhancementSettings({{kKind, "custom"}, {kChain, max_chain}}).custom_chain == max_chain,
          "32 stages are allowed");
    const json invalid_chains[] = {
        nullptr, "fxaa", 1, json::array({"fxaa", false}), json::array({"fxaa", "none"}),
        json::array({"fxaa", "future_stage"}), json::array({"FXAA"}), json::array({" fxaa"}),
        std::vector<std::string>(33, "fxaa"),
    };
    for (const auto &chain : invalid_chains) {
        const auto settings = NormalizeGameFrameEnhancementSettings({{kKind, "custom"}, {kChain, chain}});
        Check(settings.kind == "custom" && settings.custom_chain == kDefaultChain,
              "an invalid chain falls back as a whole");
    }
}

void CheckConfig(const fs::path &game) {
    const auto game_path = game.u8string();
    const auto config = game / "aether_config.json";
    const auto nested = game / "nested";
    const auto entry = nested / fs::u8path(u8"启动.exe");
    fs::create_directory(nested);
    Write(entry, "entry");
    Check(IsInherited(ReadGameFrameEnhancementSettings(nullptr)) && IsInherited(ReadGameFrameEnhancementSettings("")) &&
              IsInherited(ReadGameFrameEnhancementSettings(game_path.c_str())), "missing path and config inherit");

    constexpr std::string_view preset =
        R"({"rendering":{"frame_enhancement_kind":"preset","frame_enhancement_mode":"chain_detail","upscale_algorithm":"linear"}})";
    Write(config, preset);
    const auto settings = ReadGameFrameEnhancementSettings(game_path.c_str());
    Check(settings.kind == "preset" && settings.mode == "chain_detail", "read the game directory's settings");
    Check(ReadGameRenderingConfig(game_path.c_str()).value("upscale_algorithm", "") == std::string_view("linear"),
          "the shared rendering read preserves other options");
    Check(IsInherited(ReadGameFrameEnhancementSettings(entry.u8string().c_str())), "do not search ancestor directories");

    const auto nested_config = nested / "aether_config.json";
    const std::string custom = "\xef\xbb\xbf"
        R"({"rendering":{"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["fxaa","fsr1_easu","fxaa"]}})";
    Write(nested_config, custom);
    const auto nested_settings = ReadGameFrameEnhancementSettings(entry.u8string().c_str());
    Check(nested_settings.kind == "custom" && nested_settings.custom_chain ==
              std::vector<std::string>{"fxaa", "fsr1_easu", "fxaa"}, "read a UTF-8 BOM sidecar beside the selected entry");
    std::ifstream source(nested_config, std::ios::binary);
    Check(std::string(std::istreambuf_iterator<char>(source), {}) == custom, "reading leaves the original bytes intact");

    for (const auto *invalid : {"{", "[]", R"({"rendering":false})",
                                R"({"text":{"frame_enhancement_kind":"off"}})",
                                R"({"other":")" "\xff" R"(","rendering":{"frame_enhancement_kind":"off"}})"}) {
        Write(config, invalid);
        Check(IsInherited(ReadGameFrameEnhancementSettings(game_path.c_str())), "reject malformed or unrelated documents");
    }
    Write(config, std::string(preset) + '\0' + "trailing bytes");
    Check(IsInherited(ReadGameFrameEnhancementSettings(game_path.c_str())), "reject an embedded NUL");

    std::string bounded(preset);
    bounded.resize(1024 * 1024, ' ');
    Write(config, bounded);
    Check(ReadGameFrameEnhancementSettings(game_path.c_str()).kind == "preset", "accept the exact 1 MiB limit");
    bounded.push_back(' ');
    Write(config, bounded);
    Check(IsInherited(ReadGameFrameEnhancementSettings(game_path.c_str())), "reject an over-limit sidecar");
    fs::remove(config);
    fs::create_directory(config);
    Check(IsInherited(ReadGameFrameEnhancementSettings(game_path.c_str())), "ignore a non-file sidecar");
}

void CheckLaunchPreferences(const fs::path &game) {
    const auto path = game.u8string();
    const auto config = game / "aether_config.json";
    constexpr auto app =
        R"({"frame_enhancement_kind":"preset","frame_enhancement_mode":"chain_basic"})";
    constexpr auto portable =
        R"({"rendering":{"upscale_algorithm":"nearest","output_resolution":"2k","frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["ravu_lite_r2","fxaa","ravu_lite_r2"]}})";
    constexpr auto off = R"({"frame_enhancement_kind":"off"})";
    constexpr auto empty =
        R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":[]})";

    Check(ResolveGameFrameEnhancementSettings(path.c_str(), nullptr, nullptr).kind == "off",
          "missing preferences use off");
    const auto default_app = ResolveGameFrameEnhancementSettings(path.c_str(), nullptr, app);
    Check(default_app.Requested() && default_app.mode == "chain_basic", "app sets the default for a known game");

    Write(config, portable);
    const auto inherit = ResolveGameFrameEnhancementSettings(path.c_str(), nullptr, app);
    Check(inherit.kind == "custom" && inherit.Requested() &&
          inherit.custom_chain == std::vector<std::string>{"ravu_lite_r2", "fxaa", "ravu_lite_r2"},
          "a portable block replaces the full app default and preserves repeats");
    const auto local_off = ResolveGameFrameEnhancementSettings(path.c_str(), off, app);
    Check(local_off.kind == "off" && !local_off.Requested(), "Flutter game off stops inheritance");
    const auto local_empty = ResolveGameFrameEnhancementSettings(path.c_str(), empty, app);
    Check(local_empty.kind == "custom" && local_empty.custom_chain.empty() && !local_empty.Requested(),
          "explicit empty custom chain stays a local no-op");
    const auto large = std::string(8193, ' ') + off;
    for (const char *invalid : {"{", "[]", large.c_str(), R"({"frame_enhancement_kind":"future"})"}) {
        Check(ResolveGameFrameEnhancementSettings(path.c_str(), invalid, app).custom_chain == inherit.custom_chain,
              "an invalid override inherits from the file");
    }

    std::unique_ptr<char, decltype(&aether_game_render_free_json)> details(
        aether_game_render_read_settings_json(path.c_str()), aether_game_render_free_json);
    Check(details != nullptr, "read enriched settings through the public C entry");
    const auto rendered = json::parse(details.get());
    Check(rendered["scaling"] == "nearest" && rendered["outputResolution"] == "2k" &&
          rendered["frameEnhancement"][kChain] == inherit.custom_chain, "detail query shares the normalized block");
    Write(config, R"({"rendering":{"frame_enhancement_kind":"off"}})");
    Check(!ResolveGameFrameEnhancementSettings(path.c_str(), nullptr, app).Requested(),
          "portable off stops app inheritance");

    const auto absent = FrameEnhancementCapabilitiesJson(nullptr);
    Check(absent["presets"] == json::array() && absent["stages"] == json::array(), "optional provider omitted");
    const auto partial = FrameEnhancementCapabilitiesJson([](const GameFrameEnhancementSettings &candidate) {
        return candidate.mode == "chain_basic" || candidate.custom_chain == std::vector<std::string>{"fxaa"};
    });
    Check(partial["presets"] == json::array({"chain_basic"}) && partial["stages"] == json::array({"fxaa"}),
          "only linked choices accepted by the planner are offered");
}

} // namespace

int main() {
    try {
        CheckNormalization();
        const Scratch scratch;
        CheckLaunchPreferences(scratch.root);
        const auto portable = scratch.root / "portable";
        fs::create_directory(portable);
        CheckConfig(portable);
        std::cout << "Game frame enhancement settings and launch resolution contract passed\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
