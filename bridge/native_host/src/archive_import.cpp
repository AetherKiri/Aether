#include "aether/native_host/archive_import.h"

#include "archive_import.h"
#include <aetherunzip/error.h>
#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <new>
#include <string_view>

struct aether_archive_job {
    aether::archive::Job job;
};

namespace {
namespace fs = std::filesystem;
using nlohmann::json;

json Reply(const aether::archive::Result &result) {
    const auto status = result.status;
    auto member_names = json::array();
    for (const auto &member : result.members) {
        member_names.push_back(fs::path(member).filename().string());
    }
    return {
        {"status", status},
        {"message", status < 0 ? aether_unzip_error_message(status) : ""},
        {"format", result.format},
        {"entries", result.entries},
        {"bytes", result.bytes},
        {"encrypted", result.encrypted},
        {"requiresPassword", status == AU_ENCRYPTED || status == AU_BAD_PASSPHRASE},
        {"cancelled", status == AU_CANCELLED},
        {"destination", result.destination},
        {"gamePath", result.game_root},
        {"archiveName", result.placement.archive_name},
        {"memberNames", std::move(member_names)},
    };
}

char *Encode(const json &reply) {
    const auto text = reply.dump(-1, ' ', false, json::error_handler_t::replace);
    auto *data = static_cast<char *>(std::malloc(text.size() + 1));
    if (data) std::memcpy(data, text.c_str(), text.size() + 1);
    return data;
}

char *Failure(int status) {
    aether::archive::Result result;
    result.status = status;
    return Encode(Reply(result));
}

bool IsInside(const fs::path &root, const fs::path &path) {
    const auto relative = path.lexically_relative(root);
    return !relative.empty() && !relative.is_absolute() && *relative.begin() != "..";
}

fs::file_status PublishedGameStatus(const fs::path &root, const fs::path &game) {
    if (!IsInside(root, game)) return {};
    std::error_code error;
    const auto canonical = fs::canonical(game, error);
    if (error || !IsInside(root, canonical)) return {};
    auto current = root;
    auto status = fs::symlink_status(current, error);
    if (error || !fs::is_directory(status)) return {};
    for (const auto &part : game.lexically_relative(root)) {
        if (part == "..") return {};
        current /= part;
        status = fs::symlink_status(current, error);
        if (error || fs::is_symlink(status)) return {};
    }
    return status;
}

} // namespace

aether_archive_job *aether_archive_job_create(void) {
    return new (std::nothrow) aether_archive_job;
}

void aether_archive_job_destroy(aether_archive_job *job) {
    delete job;
}

int32_t aether_archive_job_progress(const aether_archive_job *job) {
    return job ? job->job.progress.load() : -1;
}

void aether_archive_job_cancel(aether_archive_job *job) {
    if (job) job->job.cancel = true;
}

char *aether_archive_job_inspect(aether_archive_job *job, const char *path, const char *password) {
    if (!job || !path) return nullptr;
    try {
        const auto result = job->job.inspect(path, password ? password : "");
        auto reply = Reply(result);
        reply["canStrip"] = result.placement.can_strip;
        return Encode(reply);
    } catch (...) {
        return nullptr;
    }
}

char *aether_archive_job_extract(aether_archive_job *job, const char *path,
                                 const char *library, const char *password) {
    if (!job || !path || !library) return nullptr;
    try {
        if (!fs::path(library).is_absolute()) return nullptr;
        fs::create_directories(library);
        aether::archive::clean_interrupted(library);
        return Encode(Reply(job->job.extract(path, library, password ? password : "", "smart", "keep", library)));
    } catch (...) {
        return nullptr;
    }
}

char *aether_archive_job_extract_to(aether_archive_job *job, const char *path,
                                   const char *destination, const char *password,
                                   const char *layout, const char *conflict) {
    if (!job || !path || !destination || !layout || !conflict) return nullptr;
    try {
        const std::string_view mode(layout);
        auto directory = fs::u8path(destination).lexically_normal();
        if (!directory.has_filename() && directory.has_relative_path()) directory = directory.parent_path();
        if ((mode != "direct" && mode != "strip") || !directory.is_absolute() ||
            !fs::u8path(path).is_absolute()) return Failure(AU_INVALID);
        if (job->job.cancel.load()) return Failure(AU_CANCELLED);
        std::error_code error;
        const auto destination_status = fs::symlink_status(directory, error);
        if (error) return Failure(error == std::errc::no_such_file_or_directory ? AU_NOT_FOUND : AU_IO);
        if (!fs::is_directory(destination_status)) return Failure(AU_UNSAFE_PATH);
        const auto root = fs::canonical(directory, error);
        if (error) return Failure(AU_IO);

        const auto target = root.u8string();
        const auto result = job->job.extract(path, target, password ? password : "", layout, conflict, target, false);
        auto reply = Reply(result);
        if (result.status == AU_OK && !result.game_root.empty()) {
            const auto game = fs::u8path(result.game_root);
            const auto status = PublishedGameStatus(root, game);
            if (fs::is_regular_file(status)) {
                reply["directFile"] = game.filename().u8string();
            } else if (!fs::is_directory(status)) {
                reply["gamePath"] = "";
            }
        }
        return Encode(reply);
    } catch (...) {
        return nullptr;
    }
}

void aether_archive_free_result(char *result) {
    std::free(result);
}
