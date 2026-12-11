#include "aether/native_host/archive_import.h"

#include "archive_import.h"
#include <aetherunzip/error.h>
#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <new>
#include <utility>

struct aether_archive_job {
    aether::archive::Job job;
};

namespace {

char *Encode(const aether::archive::Result &result) {
    const auto status = result.status;
    auto member_names = nlohmann::json::array();
    for (const auto &member : result.members) {
        member_names.push_back(std::filesystem::path(member).filename().string());
    }
    const auto json = nlohmann::json{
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
    }.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
    auto *data = static_cast<char *>(std::malloc(json.size() + 1));
    if (data) std::memcpy(data, json.c_str(), json.size() + 1);
    return data;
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
        return Encode(job->job.inspect(path, password ? password : ""));
    } catch (...) {
        return nullptr;
    }
}

char *aether_archive_job_extract(aether_archive_job *job, const char *path,
                                 const char *library, const char *password) {
    if (!job || !path || !library) return nullptr;
    try {
        if (!std::filesystem::path(library).is_absolute()) return nullptr;
        std::filesystem::create_directories(library);
        aether::archive::clean_interrupted(library);
        return Encode(job->job.extract(path, library, password ? password : "", "smart", "keep", library));
    } catch (...) {
        return nullptr;
    }
}

void aether_archive_free_result(char *result) {
    std::free(result);
}
