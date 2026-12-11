#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/tyrano_launch.h"
#include "tyrano_webview.h"

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <thread>
#include <unistd.h>

#include <nlohmann/json.hpp>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;
using Job = std::unique_ptr<aether_tyrano_launch_job, decltype(&aether_tyrano_launch_job_destroy)>;

class Scratch {
public:
    Scratch() : path((fs::temp_directory_path() / "aether-tyrano-XXXXXX").native()) {
        if (!mkdtemp(path.data())) throw std::runtime_error("cannot create fixture");
    }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
    std::string path;
};

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void Put(const fs::path &path, std::string_view value) {
    fs::create_directories(path.parent_path());
    std::ofstream output(path, std::ios::binary | std::ios::trunc);
    output.write(value.data(), static_cast<std::streamsize>(value.size()));
    Check(static_cast<bool>(output), "cannot write fixture");
}

std::string Read(const fs::path &path) {
    std::ifstream input(path, std::ios::binary);
    return {std::istreambuf_iterator<char>{input}, {}};
}

void Pack(const fs::path &archive, std::string_view html, const json &extra = json::object()) {
    json files = json::object();
    files["index.html"] = {{"size", html.size()}, {"offset", "0"}};
    auto &tyrano = files["tyrano"]["files"];
    tyrano["tyrano.js"] = {{"size", 0}, {"offset", "0"}};
    tyrano["plugins"]["files"]["kag"]["files"]["kag.js"] = {{"size", 0}, {"offset", "0"}};
    files["data"]["files"]["system"]["files"]["Config.tjs"] = {{"size", 8}, {"unpacked", true}};
    files.update(extra);
    const auto header = json{{"files", files}}.dump();
    const auto padding = (4 - header.size() % 4) % 4;
    std::string bytes;
    const auto append32 = [&](uint32_t value) {
        for (int shift = 0; shift < 32; shift += 8) bytes.push_back(static_cast<char>(value >> shift));
    };
    append32(4);
    append32(static_cast<uint32_t>(8 + header.size() + padding));
    append32(static_cast<uint32_t>(4 + header.size() + padding));
    append32(static_cast<uint32_t>(header.size()));
    bytes += header;
    bytes.append(padding, '\0');
    bytes += html;
    Put(archive, bytes);
}

json Launch(const Job &job, const fs::path &game, const fs::path &user) {
    const std::unique_ptr<char, decltype(&aether_tyrano_free_string)> reply(
        aether_tyrano_prepare_launch_with_job(job.get(), game.c_str(), user.c_str(), nullptr),
        &aether_tyrano_free_string);
    Check(reply != nullptr, "launch returned no result");
    return json::parse(reply.get());
}

json Launch(const fs::path &game, const fs::path &user) {
    const Job job(aether_tyrano_launch_job_create(), &aether_tyrano_launch_job_destroy);
    return Launch(job, game, user);
}

void Verify() {
    const Scratch scratch;
    const fs::path root(scratch.path);
    const auto game = root / "game";
    const auto user = root / "user";
    const auto archive = game / "resources/app.asar";
    const auto external = game / "resources/app.asar.unpacked/data/system/Config.tjs";
    const auto storage = game / "savedata/tyranoscript/local_storage.json";
    const auto unpacked = root / "unpacked";
    Put(unpacked / "index.html", "<p>Local story</p>");
    Put(unpacked / "tyrano/tyrano.js", "");
    Put(unpacked / "tyrano/plugins/kag/kag.js", "");
    Put(unpacked / "data/system/Config.tjs", "");
    const std::unique_ptr<char, decltype(&aether_tyrano_free_string)> legacy_unpacked(
        aether_tyrano_prepare_launch(unpacked.c_str(), user.c_str()), &aether_tyrano_free_string);
    Check(legacy_unpacked && json::parse(legacy_unpacked.get()).at("entry") == (unpacked / "index.html").u8string(),
          "the two-argument entry still launches unpacked projects");
    Pack(archive, "<p>中文 A</p>");
    const std::unique_ptr<char, decltype(&aether_tyrano_free_string)> legacy(
        aether_tyrano_prepare_launch(game.c_str(), user.c_str()), &aether_tyrano_free_string);
    Check(legacy && json::parse(legacy.get()).at("error") == "player_unavailable",
          "the two-argument entry keeps its unpacked-only contract");
    Check(Launch(game, user).at("error") == "asar_preparation_failed", "missing external file");
    Check(!fs::exists(game / "savedata"), "invalid project initialized save bank");

    const auto outside = root / "elsewhere/Config.tjs";
    Put(outside, "config A");
    fs::create_directories(external.parent_path().parent_path());
    fs::create_directory_symlink(outside.parent_path(), external.parent_path());
    Check(Launch(game, user).at("error") == "asar_preparation_failed", "unpacked directory symlink");
    Check(!fs::exists(game / "savedata"), "unsafe resource initialized save bank");
    fs::remove(external.parent_path());
    Put(external, "config A");

    for (const auto &bad : {
            json{{"..", {{"size", 0}, {"offset", "0"}}}},
            json{{"absolute/name", {{"size", 0}, {"offset", "0"}}}},
            json{{"back\\slash", {{"size", 0}, {"offset", "0"}}}},
            json{{"link", {{"link", "index.html"}}}},
            json{{"bounds", {{"size", 1}, {"offset", "999"}}}},
            json{{"fraction", {{"size", 0.5}, {"offset", "0"}}}},
        }) {
        Pack(archive, "<p>中文 A</p>", bad);
        Check(Launch(game, user).at("error") == "invalid_project", "invalid index accepted");
        Check(!fs::exists(game / "savedata"), "invalid index initialized save bank");
    }

    Pack(archive, "<p>中文 A</p>");
    auto first = Launch(game, user);
    const auto entry = fs::u8path(first.at("entry").get<std::string>());
    const auto resource = entry.parent_path() / "data/system/Config.tjs";
    Check(Read(entry) == "<p>中文 A</p>" && Read(resource) == "config A", "packed and unpacked bytes");
    Check(first.at("storage") == storage.u8string(), "storage belongs to original game");
    Check(Launch(game, user) == first, "reuse complete cache");
    fs::remove(resource);
    Check(Launch(game, user) == first && Read(resource) == "config A", "repair incomplete cache");
    Put(storage, R"({"slot":"中文"})");
    const auto external_time = fs::last_write_time(external);
    Put(external, "config B");
    fs::last_write_time(external, external_time);
    const auto second = Launch(game, user);
    Check(second.at("entry") != first.at("entry") &&
          Read(fs::u8path(second.at("entry").get<std::string>()).parent_path() / "data/system/Config.tjs") == "config B",
          "same-size external update refreshes cache");
    const auto archive_time = fs::last_write_time(archive);
    Pack(archive, "<p>中文 B</p>");
    fs::last_write_time(archive, archive_time);
    const auto third = Launch(game, user);
    Check(third.at("entry") != second.at("entry") && Read(third.at("entry").get<std::string>()) == "<p>中文 B</p>",
          "same-size archive update refreshes cache");
    Check(third.at("storage") == first.at("storage") && Read(storage) == R"({"slot":"中文"})",
          "cache refresh preserves saved state");

    const auto interrupted = root / "cancelled";
    const auto large = interrupted / "app.asar";
    Pack(large, "<p>test</p>");
    Put(interrupted / "app.asar.unpacked/data/system/Config.tjs", "config A");
    fs::resize_file(large, 512 * 1024 * 1024);
    const Job job(aether_tyrano_launch_job_create(), &aether_tyrano_launch_job_destroy);
    std::atomic_bool done(false);
    json cancelled;
    std::exception_ptr worker_error;
    std::thread worker([&] {
        try { cancelled = Launch(job, interrupted, user); }
        catch (...) { worker_error = std::current_exception(); }
        done = true;
    });
    while (!done && aether_tyrano_launch_job_progress(job.get()) < 0)
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    aether_tyrano_launch_job_cancel(job.get());
    worker.join();
    if (worker_error) std::rethrow_exception(worker_error);
    int64_t bytes = -1;
    Check(cancelled.at("error") == "cancelled" && !fs::exists(interrupted / "savedata") &&
          aether_runtime_cache_measure_game(user.c_str(), interrupted.c_str(), nullptr, &bytes) && bytes == 0,
          "cancellation did not publish cache files or initialize saves");
}
} // namespace

int main() {
    try {
        Verify();
        std::cout << "Native TyranoScript ASAR contract passed\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
