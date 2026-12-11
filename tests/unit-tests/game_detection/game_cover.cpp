#include "aether/native_host/game_cover.h"

#include <catch2/catch_test_macros.hpp>
#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iterator>

namespace {
namespace fs = std::filesystem;
using namespace aether::native_host;
using Json = nlohmann::json;

struct CoverFixture {
    const fs::path root = fs::temp_directory_path() /
        ("aether-cover-test-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    CoverFixture() { REQUIRE(fs::create_directory(root)); }
    ~CoverFixture() {
        std::error_code error;
        fs::remove_all(root, error);
    }

    void Write(const char *name, std::string_view data = "") const {
        std::ofstream out(root / name, std::ios::binary);
        out.write(data.data(), static_cast<std::streamsize>(data.size()));
        REQUIRE(out.good());
    }

    std::string Read(const char *name) const {
        std::ifstream file(root / name, std::ios::binary);
        return {std::istreambuf_iterator<char>(file), {}};
    }

    GameCover Find() const { return FindGameCover(root.u8string()); }
};

constexpr std::string_view kPng("\x89PNG\r\n\x1a\n", 8);
constexpr auto kDigest = "0123456789abcdef";
constexpr auto kCoverFile = "aether-cover-0123456789abcdef.png";
} // namespace

TEST_CASE("Native cover discovery matches the Godot precedence and respects explicit choices") {
    CoverFixture fixture;
    fixture.Write("Trial.XP3");
    fixture.Write(".cover.png");
    fixture.Write("background.png");
    fixture.Write("封面.png");
    fixture.Write(" cover .JPG");
    fixture.Write("Cover.WEBP");
    CHECK(fixture.Find().path == (fixture.root / "Cover.WEBP").u8string());
    fixture.Write("cover.png");
    CHECK(fixture.Find().path == (fixture.root / "cover.png").u8string());
    fixture.Write("aether_config.json", R"({"cover":{"path":"custom.jpeg"}})");
    const auto selected = FindGameCover((fixture.root / "Trial.XP3").u8string());
    CHECK(selected.path == (fixture.root / "custom.jpeg").u8string());
    fixture.Write("aether_config.json", R"({"cover":{"path":""}})");
    CHECK(fixture.Find().path.empty());
}

TEST_CASE("The native cover writer preserves other configuration and never replaces an unrelated image") {
    CoverFixture fixture;
    fixture.Write("aether_config.json", R"({"rendering":{"output_resolution":"2k"},"cover":{"path":"cover.jpg","extended":true},"text":{"encoding":"CP932"}})");
    fixture.Write(kCoverFile, "existing user data");
    CHECK(SaveGameCover(fixture.root.u8string(), kPng, kDigest) == GameCoverStatus::FileError);
    CHECK(fixture.Read(kCoverFile) == "existing user data");
    CHECK(fixture.Find().path == (fixture.root / "cover.jpg").u8string());

    fs::remove(fixture.root / kCoverFile);
    REQUIRE(SaveGameCover(fixture.root.u8string(), kPng, kDigest) == GameCoverStatus::Ok);
    CHECK(SaveGameCover(fixture.root.u8string(), kPng, kDigest) == GameCoverStatus::Ok);
    CHECK(fixture.Read(kCoverFile) == kPng);
    CHECK(fixture.Find().path == (fixture.root / kCoverFile).u8string());
    auto config = Json::parse(fixture.Read("aether_config.json"));
    CHECK(config["rendering"]["output_resolution"] == "2k");
    CHECK(config["text"]["encoding"] == "CP932");
    CHECK(config["cover"]["extended"] == true);
    CHECK(config["cover"]["source"] == "local");

    REQUIRE(ClearGameCover(fixture.root.u8string()) == GameCoverStatus::Ok);
    config = Json::parse(fixture.Read("aether_config.json"));
    CHECK(config["cover"]["path"] == "");
    CHECK(config["cover"]["extended"] == true);
    CHECK(fixture.Read(kCoverFile) == kPng);
}

TEST_CASE("Malformed cover overrides leave user configuration intact") {
    CoverFixture fixture;
    fixture.Write("cover.png");
    for (const auto *input : {
        R"({"cover":{"path":"../cover.png"}})", R"({"cover":{"path":"/cover.png"}})",
        R"({"cover":{"path":"res://cover.png"}})", R"({"cover":{"path":1}})",
        R"({"rendering":null})", "invalid json",
    }) {
        CAPTURE(input);
        fixture.Write("aether_config.json", input);
        const auto fallback = fixture.Find();
        CHECK(fallback.status == GameCoverStatus::InvalidConfig);
        CHECK(fallback.path == (fixture.root / "cover.png").u8string());
        CHECK(ClearGameCover(fixture.root.u8string()) == GameCoverStatus::InvalidConfig);
        CHECK(SaveGameCover(fixture.root.u8string(), kPng, kDigest) == GameCoverStatus::InvalidConfig);
        CHECK(fixture.Read("aether_config.json") == input);
    }
}
