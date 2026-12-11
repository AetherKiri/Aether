#include "tyrano_asar.h"

#include "aether/game_detection.h"
#include "aether/tyrano_asar.h"
#include "archive_publish.h"
#include "save_hash.h"

#include <algorithm>
#include <cstdlib>
#include <iterator>
#include <mutex>
#include <utility>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;
using game_detection::TyranoAsarMember;

class Descriptor {
public:
    explicit Descriptor(int value = -1) : value_(value) {}
    ~Descriptor() { if (value_ >= 0) close(value_); }
    Descriptor(Descriptor &&other) : value_(std::exchange(other.value_, -1)) {}
    Descriptor &operator=(Descriptor &&other) {
        std::swap(value_, other.value_);
        return *this;
    }
    int get() const { return value_; }

private:
    int value_;
};

// Walk each component relative to an already opened directory. O_NOFOLLOW
// applies to intermediate directories as well as to the requested file.
Descriptor OpenRelative(int root, const fs::path &relative) {
    Descriptor directory;
    for (auto part = relative.begin(); part != relative.end(); ++part) {
        const bool last = std::next(part) == relative.end();
        const int kind = last ? O_NONBLOCK : O_DIRECTORY;
        Descriptor child(openat(root, part->c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | kind));
        if (last || child.get() < 0) return child;
        directory = std::move(child);
        root = directory.get();
    }
    return Descriptor();
}

class Input final : public game_detection::File {
public:
    explicit Input(Descriptor descriptor) : descriptor_(std::move(descriptor)) {
        valid_ = !fstat(descriptor_.get(), &initial_) && S_ISREG(initial_.st_mode) && initial_.st_size >= 0;
    }
    bool Valid() const { return valid_; }
    uint64_t Size() const override { return valid_ ? static_cast<uint64_t>(initial_.st_size) : 0; }

    bool Unchanged() const {
        struct stat current{};
        if (!valid_ || fstat(descriptor_.get(), &current)) return false;
        const auto same_time = [](timespec a, timespec b) {
            return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
        };
        if (initial_.st_size != current.st_size) return false;
#ifdef __APPLE__
        return same_time(initial_.st_mtimespec, current.st_mtimespec) &&
               same_time(initial_.st_ctimespec, current.st_ctimespec);
#else
        return same_time(initial_.st_mtim, current.st_mtim) &&
               same_time(initial_.st_ctim, current.st_ctim);
#endif
    }

    std::string Read(uint64_t offset, size_t length) override {
        std::string bytes(length, '\0');
        size_t done = 0;
        while (done < length) {
            const auto read = pread(descriptor_.get(), bytes.data() + done, length - done,
                                    static_cast<off_t>(offset + done));
            if (read < 0 && errno == EINTR) continue;
            if (read <= 0) break;
            done += static_cast<size_t>(read);
        }
        bytes.resize(done);
        return bytes;
    }

private:
    Descriptor descriptor_;
    struct stat initial_{};
    bool valid_ = false;
};

class Progress {
public:
    Progress(aether_tyrano_launch_job &job, uint64_t total, int start)
        : job_(job), total_(total), start_(start) {}

    bool Update(size_t bytes) {
        if (job_.cancelled.load()) return false;
        done_ += bytes;
        if (total_) job_.progress.store(start_ + static_cast<int>(50.0 * done_ / total_));
        return true;
    }

private:
    aether_tyrano_launch_job &job_;
    uint64_t total_;
    int start_;
    uint64_t done_ = 0;
};

// Keep packing and copying bounded by the input's verified layout. A digest
// of unpacked bytes is checked again during extraction after reopening them.
bool Stream(Input &input, uint64_t offset, uint64_t size, Progress &progress,
            Sha256 *digest, int output = -1) {
    if (!progress.Update(0)) return false;
    while (size) {
        const auto count = static_cast<size_t>(std::min<uint64_t>(size, 256 * 1024));
        const auto chunk = input.Read(offset, count);
        if (chunk.size() != count || (digest && !digest->Update(chunk.data(), chunk.size()))) return false;
        if (output >= 0) {
            size_t done = 0;
            while (done < count) {
                const auto written = write(output, chunk.data() + done, count - done);
                if (written < 0 && errno == EINTR) continue;
                if (written <= 0) return false;
                done += static_cast<size_t>(written);
            }
        }
        if (!progress.Update(count)) return false;
        offset += count;
        size -= count;
    }
    return true;
}

class Stage {
public:
    explicit Stage(const fs::path &parent) : path_((parent / ".partial-XXXXXX").native()) {
        if (!mkdtemp(path_.data())) path_.clear();
    }
    ~Stage() {
        if (path_.empty()) return;
        std::error_code error;
        fs::remove_all(path_, error);
    }
    const std::string &Path() const { return path_; }

private:
    std::string path_;
};

bool Complete(const fs::path &destination, std::string_view fingerprint,
              const std::vector<TyranoAsarMember> &members, const aether_tyrano_launch_job &job) {
    const Descriptor directory(open(destination.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC));
    Input marker(OpenRelative(directory.get(), "complete"));
    if (!marker.Valid() || marker.Size() != fingerprint.size() ||
        marker.Read(0, fingerprint.size()) != fingerprint) return false;
    return std::all_of(members.begin(), members.end(), [&](const auto &member) {
        if (job.cancelled.load()) return false;
        const Input file(OpenRelative(directory.get(), fs::path("project") / fs::u8path(member.relative)));
        return file.Valid() && file.Size() == member.size;
    });
}

} // namespace

fs::path PrepareTyranoAsar(const fs::path &game_root, const fs::path &relative_archive,
                          const fs::path &game_cache, aether_tyrano_launch_job &job) {
    job.progress.store(0);
    const Descriptor root(open(fs::canonical(game_root).c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC));
    Input archive(OpenRelative(root.get(), relative_archive));
    std::vector<TyranoAsarMember> members;
    if (job.cancelled.load() || !archive.Valid() || !game_detection::ReadTyranoAsarIndex(archive, &members)) return {};

    const auto unpacked = fs::u8path(relative_archive.u8string() + ".unpacked");
    uint64_t hash_bytes = archive.Size();
    uint64_t copy_bytes = 0;
    for (const auto &member : members) {
        copy_bytes += member.size;
        if (member.unpacked) hash_bytes += member.size;
    }

    Progress hashing(job, hash_bytes, 0);
    Sha256 fingerprint;
    constexpr std::string_view version = "aether-tyrano-asar-v1";
    if (!fingerprint.Update(version.data(), version.size()) ||
        !Stream(archive, 0, archive.Size(), hashing, &fingerprint) || !archive.Unchanged()) return {};
    // The archive hash already binds the ordered names and sizes in the
    // index. Fold in one fixed-width digest per external member.
    std::vector<std::string> external_hashes(members.size());
    for (size_t i = 0; i < members.size(); ++i) {
        const auto &member = members[i];
        if (!member.unpacked) continue;
        Input external(OpenRelative(root.get(), unpacked / fs::u8path(member.relative)));
        Sha256 hash;
        if (!external.Valid() || external.Size() != member.size ||
            !Stream(external, 0, member.size, hashing, &hash) || !external.Unchanged()) return {};
        auto &digest = external_hashes[i];
        digest = hash.Finish();
        if (digest.empty() || !fingerprint.Update(digest.data(), digest.size())) return {};
    }
    const auto key = fingerprint.Finish();
    if (key.empty() || job.cancelled.load()) return {};

    const auto parent = game_cache / "tyrano";
    const auto destination = parent / key;
    const auto entry = destination / "project/index.html";
    std::error_code error;
    const auto status = fs::symlink_status(parent, error);
    if (status.type() == fs::file_type::not_found) error.clear();
    if (error || (status.type() != fs::file_type::not_found && !fs::is_directory(status))) return {};
    fs::create_directory(parent, error);
    if (error) return {};
    if (Complete(destination, key, members, job)) {
        job.progress.store(100);
        return entry;
    }

    const Stage stage(parent);
    if (stage.Path().empty()) return {};
    const auto project = fs::path(stage.Path()) / "project";
    Progress copying(job, copy_bytes, 50);
    for (size_t i = 0; i < members.size(); ++i) {
        if (job.cancelled.load()) return {};
        const auto &member = members[i];
        const auto relative = fs::u8path(member.relative);
        const auto output = project / relative;
        fs::create_directories(output.parent_path(), error);
        if (error) return {};
        const Descriptor file(open(output.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600));
        if (file.get() < 0) return {};
        if (member.unpacked) {
            Input external(OpenRelative(root.get(), unpacked / relative));
            Sha256 hash;
            if (!external.Valid() || external.Size() != member.size ||
                !Stream(external, 0, member.size, copying, &hash, file.get()) ||
                hash.Finish() != external_hashes[i] || !external.Unchanged()) return {};
        } else if (!Stream(archive, member.offset, member.size, copying, nullptr, file.get())) {
            return {};
        }
    }
    if (job.cancelled.load() || !archive.Unchanged()) return {};

    const auto marker_path = fs::path(stage.Path()) / "complete";
    {
        const Descriptor marker(open(marker_path.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600));
        if (marker.get() < 0 || write(marker.get(), key.data(), key.size()) != static_cast<ssize_t>(key.size())) return {};
    }
    // Only complete stages become visible as cache entries. A second caller
    // in this process can reuse an entry another worker published.
    static std::mutex publish_mutex;
    const std::lock_guard lock(publish_mutex);
    if (job.cancelled.load()) return {};
    if (!Complete(destination, key, members, job)) {
        if (job.cancelled.load()) return {};
        fs::remove_all(destination, error);
        if (error || (aether_archive_rename_exclusive(AT_FDCWD, stage.Path().c_str(), AT_FDCWD, destination.c_str()) &&
                      !Complete(destination, key, members, job))) return {};
    }
    job.progress.store(100);
    return entry;
}

} // namespace aether::native_host
