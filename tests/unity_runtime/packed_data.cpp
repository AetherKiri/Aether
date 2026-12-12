#include "../../bridge/unity_runtime/legacy_settings.h"
#include "packed_data.h"
#include <catch2/catch_test_macros.hpp>
#include <lz4.h>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>

namespace {
namespace fs = std::filesystem;
struct Folder {
    fs::path path;
    Folder() {
        // Parallel CTest processes can see the same clock tick. Another test
        // can even remove its directory between mkdir and the library's stat.
        const auto root = fs::temp_directory_path();
        auto id = std::chrono::steady_clock::now().time_since_epoch().count();
        for (;;) {
            path = root / ("aether-unity-" + std::to_string(id++));
            std::error_code error;
            if (fs::create_directory(path, error)) break;
            if (error && error != std::errc::file_exists)
                throw fs::filesystem_error("Cannot create Unity test directory", path, error);
        }
    }
    Folder(const Folder &) = delete;
    Folder &operator=(const Folder &) = delete;
    ~Folder() { std::error_code ignored; fs::remove_all(path, ignored); }
};

void Number(std::string &out, uint64_t value, unsigned width) {
    while (width) out.push_back(static_cast<char>(value >> (8 * --width)));
}

std::string Lz4(const std::string &input) {
    std::string result(LZ4_compressBound(static_cast<int>(input.size())), 0);
    int size = LZ4_compress_default(input.data(), result.data(), input.size(), result.size());
    REQUIRE(size > 0);
    result.resize(size);
    return result;
}

std::string Bundle(const char *member, bool atEnd) {
    std::string directory(16, 0), payload;
    Number(directory, 2, 4);
    for (const std::string part : {"abc", "defgh"}) {
        const auto data = Lz4(part);
        Number(directory, part.size(), 4); Number(directory, data.size(), 4); Number(directory, 3, 2);
        payload += data;
    }
    Number(directory, 2, 4);
    Number(directory, 0, 8); Number(directory, 5, 8); Number(directory, 0, 4);
    directory += "globalgamemanagers"; directory.push_back(0);
    Number(directory, 5, 8); Number(directory, 3, 8); Number(directory, 0, 4);
    directory += member; directory.push_back(0);
    const auto table = Lz4(directory);
    std::string header("UnityFS\0", 8);
    Number(header, 6, 4);
    header.append("5.x.x\0", 6); header.append("2018.2.19f1"); header.push_back(0);
    Number(header, header.size() + 20 + table.size() + payload.size(), 8);
    Number(header, table.size(), 4); Number(header, directory.size(), 4);
    Number(header, 0x43 | (atEnd ? 0x80 : 0), 4);
    return header + (atEnd ? payload + table : table + payload);
}
std::string Read(const fs::path &file) {
    std::ifstream in(file, std::ios::binary);
    return {std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>()};
}
}

TEST_CASE("UnityFS reads members spanning LZ4 blocks with a prefix or suffix directory") {
    Folder dir;
    for (bool atEnd : {false, true}) {
        const auto source = dir.path / "data.unity3d";
        const auto out = dir.path / (atEnd ? "suffix" : "prefix");
        std::ofstream(source, std::ios::binary) << Bundle("Resources/scene.resS", atEnd);
        aether::unity::UnpackPlayerData(source, out);
        CHECK(Read(out / "globalgamemanagers") == "abcde");
        CHECK(Read(out / "Resources/scene.resS") == "fgh");
        CHECK_THROWS(aether::unity::UnpackPlayerData(source, out));
        CHECK(Read(out / "globalgamemanagers") == "abcde");
    }
}

TEST_CASE("UnityFS rejects truncated data and path aliases without publishing partial output") {
    Folder dir;
    const auto source = dir.path / "data.unity3d", out = dir.path / "loose";
    for (const auto &bytes : {Bundle("../escaped", false), Bundle("globalgamemanagers", false),
                              Bundle("valid", true).substr(0, 48)}) {
        std::ofstream(source, std::ios::binary) << bytes;
        CHECK_THROWS(aether::unity::UnpackPlayerData(source, out));
        CHECK_FALSE(fs::exists(out));
        CHECK_FALSE(fs::exists(dir.path / "escaped"));
    }
}

TEST_CASE("Legacy renderer selection writes only BuildSettings in a version-matched copy") {
    auto little = [](std::string &s, uint32_t value) {
        for (int i = 0; i < 4; ++i) s.push_back(static_cast<char>(value >> (8 * i)));
    };
    for (const std::string version : {"2017.4.8f1", "2018.2.19f1"}) {
        Folder folder;
        const auto path = folder.path / "globalgamemanagers";
        std::string settings(4 * 4 + 16 + 16, 0);
        little(settings, static_cast<uint32_t>(version.size()));
        settings.append(version);
        while (settings.size() % 4) settings.push_back(0);
        settings.append(12, 0); // empty build string and two empty hash maps
        little(settings, 2);
        const auto renderer = settings.size();
        little(settings, 2);
        little(settings, 21);

        std::string table = version;
        table.push_back(0);
        little(table, 5);
        table.push_back(0);
        little(table, 1);
        little(table, 141);
        table.append(19, 0);
        little(table, 1);
        while (table.size() % 4) table.push_back(0);
        table.append(12, 0); // path ID and offset into the data section
        little(table, static_cast<uint32_t>(settings.size()));
        little(table, 0);
        std::string serialized;
        Number(serialized, table.size(), 4);
        Number(serialized, 20 + table.size() + settings.size(), 4);
        Number(serialized, 17, 4);
        Number(serialized, 20 + table.size(), 4);
        serialized.append(4, 0);
        serialized += table + settings;
        std::ofstream(path, std::ios::binary) << serialized;
        using aether::unity::LegacyRenderer;
        REQUIRE_THROWS(aether::unity::SelectLegacyRenderer(path, "2022.3.62f3", LegacyRenderer::Metal));
        REQUIRE(Read(path) == serialized);
        for (auto api : {LegacyRenderer::Metal, LegacyRenderer::OpenGLCore, LegacyRenderer::OpenGLES3}) {
            aether::unity::SelectLegacyRenderer(path, version, api);
            serialized[20 + table.size() + renderer] = static_cast<char>(api);
            REQUIRE(Read(path) == serialized);
        }
        serialized[20 + table.size() + renderer - 4] = 12;
        std::ofstream(path, std::ios::binary) << serialized;
        REQUIRE_THROWS(aether::unity::SelectLegacyRenderer(path, version, LegacyRenderer::Metal));
        REQUIRE(Read(path) == serialized);
    }
}
