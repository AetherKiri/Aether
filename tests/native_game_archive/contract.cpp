#include "aether/native_host/archive_import.h"
#include "aether/game_detection.h"

#include <aetherunzip/error.h>
#include <archive.h>
#include <archive_entry.h>
#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <initializer_list>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;
using Job = std::unique_ptr<aether_archive_job, decltype(&aether_archive_job_destroy)>;

void Check(bool passed, const char *message) {
    if (!passed) throw std::runtime_error(message);
}

struct Fixture {
    const fs::path root = fs::canonical(fs::temp_directory_path()) /
        ("aether-shared-archive-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    Fixture() { Check(fs::create_directory(root), "create the test directory"); }
    ~Fixture() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

std::string Read(const fs::path &path) {
    std::ifstream stream(path, std::ios::binary);
    Check(static_cast<bool>(stream), "read the archive fixture");
    return {std::istreambuf_iterator<char>(stream), {}};
}

void Write(const fs::path &path, std::string_view data) {
    fs::create_directories(path.parent_path());
    std::ofstream stream(path, std::ios::binary);
    stream.write(data.data(), static_cast<std::streamsize>(data.size()));
    stream.close();
    Check(static_cast<bool>(stream), "write the archive fixture");
}

void Zip(const fs::path &path,
         std::initializer_list<std::pair<const char *, std::string_view>> members) {
    std::unique_ptr<archive, decltype(&archive_write_free)> zip(archive_write_new(), archive_write_free);
    Check(zip && archive_write_set_format_zip(zip.get()) == ARCHIVE_OK &&
          archive_write_open_filename(zip.get(), path.c_str()) == ARCHIVE_OK, "create the ZIP");
    for (const auto &[name, data] : members) {
        std::unique_ptr<archive_entry, decltype(&archive_entry_free)> entry(archive_entry_new(), archive_entry_free);
        Check(static_cast<bool>(entry), "create the archive entry");
        archive_entry_set_pathname(entry.get(), name);
        archive_entry_set_filetype(entry.get(), AE_IFREG);
        archive_entry_set_perm(entry.get(), 0600);
        archive_entry_set_size(entry.get(), data.size());
        Check(archive_write_header(zip.get(), entry.get()) == ARCHIVE_OK &&
              archive_write_data(zip.get(), data.data(), data.size()) == static_cast<la_ssize_t>(data.size()),
              "write the ZIP member");
    }
    Check(archive_write_close(zip.get()) == ARCHIVE_OK, "close the ZIP");
}

Job NewJob() {
    Job job(aether_archive_job_create(), aether_archive_job_destroy);
    Check(static_cast<bool>(job), "allocate a native archive job");
    return job;
}

json Result(char *text) {
    std::unique_ptr<char, decltype(&aether_archive_free_result)> response(text, aether_archive_free_result);
    Check(static_cast<bool>(response), "get the native archive result");
    return json::parse(response.get());
}

json Extract(const fs::path &archive, const fs::path &target, const char *mode, const char *conflict) {
    const auto job = NewJob();
    return Result(aether_archive_job_extract_to(job.get(), archive.c_str(), target.c_str(), "", mode, conflict));
}

void CheckAlias(const json &result, const fs::path &path) {
    Check(result.at("status") == AU_OK && result.at("gamePath") == path.generic_u8string() &&
          result.at("directFile") == path.filename().generic_u8string() && fs::is_regular_file(path),
          "return the final regular file and its exact basename");
    const auto metadata = aether::game_detection::Inspect(aether::game_detection::DiskFiles(), path.generic_u8string());
    Check(metadata.engine == "xsystem4" && metadata.root == path.parent_path().generic_u8string(),
          "the alias still resolves to the System 4 directory");
}

void Exercise(std::string_view ain, std::string_view ini, std::string_view slot_data) {
    const Fixture fixture;
    const auto path = fixture.root;
    const auto full = path / "System4.zip";
    const auto addon = path / "Addon.zip";
    constexpr auto slot = "savedata/xsystem4/9676af5831b240a3/checkpoint.asd";
    constexpr auto ar_data = "!<arch>\n";
    Zip(full, {{"Wrapper/fixture.ain", ain}, {"Wrapper/System40.ini", ini}});
    Zip(addon, {{"Project/Archive.a", ar_data}});
    const auto shared = path / "Shared";
    Write(shared / slot, slot_data);
    Write(shared / "sibling.dat", "other game");
    Write(shared / "Extracting-other/aether-import-in-progress.json", "Aether archive import v1");

    auto job = NewJob();
    const auto inspected = Result(aether_archive_job_inspect(job.get(), full.c_str(), ""));
    Check(inspected.at("canStrip") == true && inspected.at("entries") == 2,
          "inspect exposes strip for a single wrapper");
    const auto flat = path / "flat.zip";
    Zip(flat, {{"fixture.ain", ain}, {"System40.ini", ini}});
    job = NewJob();
    Check(Result(aether_archive_job_inspect(job.get(), flat.c_str(), "")).at("canStrip") == false,
          "inspect rejects strip for a flat archive");

    const auto missing = path / "Never created";
    Check(Extract(full, missing, "strip", "keep").at("status") == AU_NOT_FOUND && !fs::exists(missing),
          "the authorized destination must already exist");
    job = NewJob();
    Check(!aether_archive_job_extract_to(job.get(), full.c_str(), nullptr, "", "strip", "keep") &&
          !aether_archive_job_extract_to(job.get(), full.c_str(), shared.c_str(), "", nullptr, "keep") &&
          !aether_archive_job_extract_to(job.get(), full.c_str(), shared.c_str(), "", "strip", nullptr),
          "a missing destination or explicit choice cannot select a default");
    Check(Extract(full, "relative-destination", "strip", "keep").at("status") == AU_INVALID &&
          Extract("relative-source.zip", shared, "strip", "keep").at("status") == AU_INVALID,
          "both native paths must be absolute");
    Check(Extract(full, shared, "smart", "keep").at("status") == AU_INVALID &&
          Extract(full, shared, "strip", "invalid").at("status") == AU_INVALID,
          "invalid explicit options cannot fall back to smart or another policy");
    Check(Extract(flat, shared, "strip", "keep").at("status") == AU_INVALID &&
          !fs::exists(shared / "fixture.ain"), "invalid strip publishes no files");

    job = NewJob();
    aether_archive_job_cancel(job.get());
    const auto cancelled = Result(aether_archive_job_extract_to(job.get(), full.c_str(), shared.c_str(),
                                                               "", "strip", "keep"));
    Check(cancelled.at("cancelled") == true && cancelled.at("gamePath") == "" &&
          !cancelled.contains("directFile") && !fs::exists(shared / "fixture.ain"),
          "cancelled extraction publishes no alias");

    const auto original = Read(full);
    const auto split = path / "Split.zip";
    const auto first = fs::path(split.string() + ".001");
    const auto second = fs::path(split.string() + ".002");
    const std::string_view zip_data(original);
    Write(first, zip_data.substr(0, zip_data.size() / 2));
    Write(second, zip_data.substr(zip_data.size() / 2));
    const auto strip = Extract(second, shared.string() + "/", "strip", "keep");
    CheckAlias(strip, shared / "fixture.ain");
    Check(strip.at("memberNames") == json::array({"Split.zip.001", "Split.zip.002"}) &&
          Read(shared / "fixture.ain") == ain && Read(shared / "System40.ini") == ini &&
          Read(shared / slot) == slot_data && Read(shared / "sibling.dat") == "other game" &&
          fs::is_regular_file(shared / "Extracting-other/aether-import-in-progress.json"),
          "extract a multipart AIN project and preserve the original shared files");

    const auto collection = path / "Collection";
    const auto project = collection / "Project";
    Write(project / "fixture.ain", ain);
    Write(project / "System40.ini", ini);
    Write(project / slot, slot_data);
    Write(project / "Archive.a", "existing archive");
    const auto stopped = Extract(addon, collection, "direct", "stop");
    Check(stopped.at("status") == AU_EXISTS && stopped.at("gamePath") == "" &&
          !stopped.contains("directFile") && !fs::exists(project / "Archive (2).a"),
          "stop detects collisions before creating an alias");
    const auto skipped = Extract(addon, collection, "direct", "skip");
    Check(skipped.at("status") == AU_OK && skipped.at("gamePath") == "" &&
          !skipped.contains("directFile") && Read(project / "Archive.a") == "existing archive",
          "skip does not register the original colliding file");
    CheckAlias(Extract(addon, collection, "direct", "keep"), project / "Archive (2).a");
    Check(Read(project / "Archive (2).a") == ar_data && Read(project / "Archive.a") == "existing archive" &&
          Read(project / slot) == slot_data, "keep resolves the actual alias without touching the old slot");
    CheckAlias(Extract(addon, collection, "direct", "replace"), project / "Archive.a");
    Check(Read(project / "Archive.a") == ar_data && Read(project / slot) == slot_data,
          "replace only writes matching archive members");

    const auto linked = path / "Linked collection";
    fs::create_directory(linked);
    fs::create_directory_symlink(project, linked / "Project");
    const auto unsafe = Extract(addon, linked, "direct", "keep");
    Check(unsafe.at("status") == AU_UNSAFE_PATH && unsafe.at("gamePath") == "" &&
          !unsafe.contains("directFile") && !fs::exists(project / "Archive (3).a"),
          "a linked subdirectory cannot publish an alias");
    const auto linked_root = path / "Linked destination";
    fs::create_directory_symlink(shared, linked_root);
    Check(Extract(full, linked_root, "strip", "keep").at("status") == AU_UNSAFE_PATH &&
          Read(shared / slot) == slot_data, "reject a linked destination");

    const auto managed = path / "Original Smart";
    job = NewJob();
    const auto smart = Result(aether_archive_job_extract(job.get(), full.c_str(), managed.c_str(), ""));
    Check(smart.at("status") == AU_OK && smart.at("gamePath") == (managed / "Wrapper").generic_u8string() &&
          !smart.contains("directFile") && Read(managed / "Wrapper/fixture.ain") == ain &&
          Read(full) == original, "the original managed smart entry still publishes its own directory");
}
} // namespace

int main(int argc, char **argv) {
    try {
        if (argc == 1) {
            Exercise("Authored AIN placement sample", "CodeName = \"fixture.ain\"\n",
                     std::string_view("\0existing AliceSoft checkpoint\x02", 31));
        } else if (argc == 3) {
            const fs::path authored = argv[1];
            Exercise(Read(authored / "fixture.ain"), Read(authored / "System40.ini"), Read(argv[2]));
        } else {
            std::cerr << "Usage: aether-native-game-archive-contract [authored-game checkpoint]\n";
            return 2;
        }
        std::cout << "native game archive placement contract passed\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
