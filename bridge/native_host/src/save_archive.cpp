#include "aether/native_host/save_archive.h"

#include "aether/game_detection.h"
#include "path_utils.h"
#include "archive_publish.h"
#include "save_archive_internal.h"
#include "save_hash.h"

#include <archive.h>
#include <archive_entry.h>
#include <nlohmann/json.hpp>
#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#endif
#include <algorithm>
#include <array>
#include <atomic>
#include <ctime>
#include <locale.h>
#include <fstream>
#include <memory>
#include <mutex>
#include <set>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;
using Json = nlohmann::json;
using aether::game_detection::paths::FileName;
using aether::game_detection::paths::Trim;

constexpr std::string_view kManifest = "aether-save.json";
constexpr uint64_t kMaxFile = 128 * 1024 * 1024;
constexpr uint64_t kMaxTotal = 1024 * 1024 * 1024;
constexpr uint64_t kMaxManifest = 4 * 1024 * 1024;
constexpr size_t kMaxFiles = 10000;
constexpr size_t kChunkSize = 64 * 1024;
constexpr std::string_view kStagingPrefix = ".aether-save-stage-";

// libarchive uses LC_CTYPE when converting entry paths. Set it only for
// this thread so ZIP names stay UTF-8 without changing the app or provider locale.
class ArchiveLocale {
public:
    ArchiveLocale() {
        locale_ = newlocale(LC_CTYPE_MASK, "C.UTF-8", nullptr);
        if (!locale_) locale_ = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nullptr);
        if (locale_) previous_ = uselocale(locale_);
    }

    ~ArchiveLocale() {
        if (previous_) uselocale(previous_);
        if (locale_) freelocale(locale_);
    }

    explicit operator bool() const { return previous_ != nullptr; }

private:
    locale_t locale_ = nullptr;
    locale_t previous_ = nullptr;
};

std::string ArchivePath(std::string_view path) {
#if defined(__APPLE__)
    if (!std::all_of(path.begin(), path.end(), [](unsigned char byte) { return byte < 0x80; })) {
        // Apple libarchive decomposes ZIP names. Use the same spelling in the manifest.
        const auto text = CFStringCreateWithBytes(kCFAllocatorDefault,
            reinterpret_cast<const UInt8 *>(path.data()), path.size(), kCFStringEncodingUTF8, false);
        if (!text) return {};
        const auto normalized = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, text);
        CFRelease(text);
        if (!normalized) return {};
        CFStringNormalize(normalized, kCFStringNormalizationFormD);
        const auto capacity = CFStringGetMaximumSizeForEncoding(CFStringGetLength(normalized), kCFStringEncodingUTF8) + 1;
        std::string result(capacity, '\0');
        const bool encoded = CFStringGetCString(normalized, result.data(), capacity, kCFStringEncodingUTF8);
        CFRelease(normalized);
        if (!encoded) return {};
        result.resize(std::char_traits<char>::length(result.c_str()));
        return result;
    }
#endif
    return std::string(path);
}

bool SafeRelative(std::string_view value) {
    if (value.empty() || value.find_first_of("\\:") != value.npos || value.find('\0') != value.npos) {
        return false;
    }
    while (true) {
        const auto slash = value.find('/');
        const auto part = value.substr(0, slash);
        if (part.empty() || part == "." || part == "..") return false;
        if (slash == value.npos) return true;
        value.remove_prefix(slash + 1);
    }
}

bool Allowed(const SaveBank &bank, std::string_view relative) {
    constexpr std::string_view ignored[] = {
        ".DS_Store", "Thumbs.db", "desktop.ini", "krkr.console.log", ".aether-local-bank-v1",
    };
    const auto first = relative.substr(0, relative.find('/'));
    const auto file = FileName(relative);
    for (const auto &part : fs::u8path(relative)) {
        if (part.u8string().compare(0, kStagingPrefix.size(), kStagingPrefix) == 0) return false;
    }
    return SafeRelative(relative) && std::find(bank.exclude.begin(), bank.exclude.end(), first) == bank.exclude.end() &&
           std::find(std::begin(ignored), std::end(ignored), file) == std::end(ignored) &&
           (bank.files.empty() || std::any_of(bank.files.begin(), bank.files.end(), [&](const auto &allowed) {
               return allowed == relative || ArchivePath(allowed) == relative;
           }));
}

bool SafeTarget(const fs::path &root, std::string_view relative) {
    if (!root.is_absolute() || !SafeRelative(relative)) return false;
    const auto no_link = [](const fs::path &path) {
        std::error_code error;
        const auto status = fs::symlink_status(path, error);
        return !fs::is_symlink(status) && (!error || error == std::errc::no_such_file_or_directory);
    };
    if (!no_link(root)) return false;
    auto current = root;
    for (const auto &part : fs::u8path(relative)) {
        current /= part;
        if (!no_link(current)) return false;
    }
    return true;
}

struct SaveFile {
    uint64_t size = 0;
    std::string digest;
};

struct ExportEntry {
    fs::path path;
    SaveFile content;
};

using ExportEntries = std::map<std::string, ExportEntry>;

std::string Collect(const SaveBanks &banks, const SaveArchiveSource &source, const SaveArchiveFiles &overlay,
                    ExportEntries &entries, uint64_t &bytes) {
    std::set<std::string> names;
    const auto add = [&](const fs::path &path, std::string name) -> std::string {
        std::error_code error;
        const auto size = fs::file_size(path, error);
        if (error) return "read_failed";
        if (size > kMaxFile || size > kMaxTotal - bytes || entries.size() == kMaxFiles) return "too_large";
        if (name.empty() || !names.insert(game_detection::DiskFiles().Lower(name)).second) return "unsafe_path";
        entries.emplace(std::move(name), ExportEntry{path, {size, {}}});
        bytes += size;
        return {};
    };
    for (const auto &entry : banks) {
        const auto &key = entry.first;
        const auto &bank = entry.second;
        if (!SafeRelative(key) || key.find('/') != key.npos || !bank.root.is_absolute()) return "unsafe_path";
        std::error_code error;
        const auto state = fs::symlink_status(bank.root, error);
        if (error == std::errc::no_such_file_or_directory) continue;
        if (error || !fs::is_directory(state)) return fs::is_symlink(state) ? "unsafe_path" : "read_failed";
        if (!bank.files.empty()) {
            for (const auto &relative : bank.files) {
                const std::string_view filename = key == source.bank && relative == source.member
                    ? source.filename : std::string_view(relative);
                if (!Allowed(bank, relative) || !SafeTarget(bank.root, filename)) return "unsafe_path";
                const auto path = bank.root / fs::u8path(filename);
                const auto file = fs::status(path, error);
                if (error == std::errc::no_such_file_or_directory) continue;
                if (error) return "read_failed";
                if (fs::is_regular_file(file)) {
                    const auto failure = add(path, ArchivePath(key + "/" + relative));
                    if (!failure.empty()) return failure;
                }
            }
            continue;
        }
        for (fs::recursive_directory_iterator it(bank.root, error), end; !error && it != end; it.increment(error)) {
            const auto relative = it->path().lexically_relative(bank.root).generic_u8string();
            const auto status = it->symlink_status(error);
            if (error) return "read_failed";
            if (!Allowed(bank, relative)) {
                if (fs::is_directory(status)) it.disable_recursion_pending();
                continue;
            }
            if (fs::is_symlink(status)) return "unsafe_path";
            if (fs::is_regular_file(status)) {
                const auto failure = add(it->path(), ArchivePath(key + "/" + relative));
                if (!failure.empty()) return failure;
            }
        }
        if (error) return "read_failed";
    }
    for (const auto &[member, path] : overlay) {
        if (!SafeRelative(member)) return "unsafe_path";
        auto name = ArchivePath(member);
        if (names.count(game_detection::DiskFiles().Lower(name))) continue;
        std::error_code error;
        const auto status = fs::symlink_status(path, error);
        if (fs::is_symlink(status)) return "unsafe_path";
        if (error || !fs::is_regular_file(status)) return "read_failed";
        const auto failure = add(path, std::move(name));
        if (!failure.empty()) return failure;
    }
    return {};
}

class SaveStaging {
public:
    explicit SaveStaging(const fs::path &parent) {
        static std::atomic<uint64_t> serial{0};
        for (int attempt = 0; attempt < 32; ++attempt) {
            auto candidate = parent / (std::string(kStagingPrefix) + std::to_string(serial++));
            if (mkdir(candidate.c_str(), 0700) == 0) {
                directory_ = std::move(candidate);
                break;
            }
            if (errno != EEXIST) break;
        }
    }

    ~SaveStaging() {
        if (directory_.empty()) return;
        std::error_code error;
        fs::remove_all(directory_, error);
    }

    SaveStaging(const SaveStaging &) = delete;
    SaveStaging &operator=(const SaveStaging &) = delete;

    bool Valid() const { return !directory_.empty(); }
    fs::path File(std::string_view name) const { return directory_ / fs::u8path(name); }
    void Retain() { directory_.clear(); } // Keep originals after a failed rollback.

private:
    fs::path directory_;
};

bool Publish(const fs::path &source, const fs::path &destination) {
    return aether_archive_rename_exclusive(AT_FDCWD, source.c_str(), AT_FDCWD, destination.c_str()) == 0;
}

bool StartEntry(archive *zip, const std::string &name, uint64_t size) {
    std::unique_ptr<archive_entry, decltype(&archive_entry_free)> entry(archive_entry_new(), archive_entry_free);
    if (!entry) return false;
    archive_entry_set_pathname_utf8(entry.get(), name.c_str());
    archive_entry_set_filetype(entry.get(), AE_IFREG);
    archive_entry_set_perm(entry.get(), 0600);
    archive_entry_set_size(entry.get(), static_cast<la_int64_t>(size));
    return archive_write_header(zip, entry.get()) == ARCHIVE_OK;
}

std::string DateUTC() {
    time_t now = std::time(nullptr);
    std::tm utc{};
    char text[20]{};
    if (gmtime_r(&now, &utc)) std::strftime(text, sizeof(text), "%Y-%m-%dT%H:%M:%S", &utc);
    return text;
}

std::string WriteEntries(archive *zip, ExportEntries &entries) {
    std::array<char, kChunkSize> buffer;
    for (auto &[name, entry] : entries) {
        std::ifstream source(entry.path, std::ios::binary);
        if (!source || !StartEntry(zip, name, entry.content.size)) return "read_failed";
        Sha256 hash;
        auto remaining = entry.content.size;
        while (remaining > 0) {
            const auto chunk = static_cast<size_t>(std::min<uint64_t>(remaining, buffer.size()));
            if (!source.read(buffer.data(), chunk) || !hash.Update(buffer.data(), chunk)) return "read_failed";
            if (archive_write_data(zip, buffer.data(), chunk) != static_cast<la_ssize_t>(chunk)) return "write_failed";
            remaining -= chunk;
        }
        if (source.peek() != std::char_traits<char>::eof()) return "read_failed";
        if (archive_write_finish_entry(zip) != ARCHIVE_OK) return "write_failed";
        entry.content.digest = hash.Finish();
        if (entry.content.digest.empty()) return "read_failed";
    }
    return {};
}

std::string CheckManifest(const std::string &manifest, std::string_view name, std::string_view engine,
                          const std::map<std::string, SaveFile> &entries) {
    const auto document = Json::parse(manifest, nullptr, false);
    if (!document.is_object() || !document.contains("format") || document["format"] != "aether-saves" ||
        !document.contains("version") || document["version"] != 1 || !document.contains("files") ||
        !document["files"].is_array() || document["files"].size() != entries.size() || entries.empty()) {
        return "invalid_archive";
    }
    if (!document.contains("game_name") || document["game_name"] != name ||
        !document.contains("engine") || document["engine"] != engine) return "different_game";
    std::set<std::string> seen;
    for (const auto &record : document["files"]) {
        if (!record.is_object() || !record.contains("path") || !record["path"].is_string() ||
            !record.contains("size") || !record["size"].is_number_unsigned() ||
            !record.contains("sha256") || !record["sha256"].is_string()) return "invalid_archive";
        const auto &original_path = record["path"].get_ref<const std::string &>();
        if (!SafeRelative(original_path)) return "invalid_archive";
        const auto path = ArchivePath(original_path);
        const auto entry = entries.find(path);
        if (!seen.insert(path).second || entry == entries.end() || record["size"] != entry->second.size ||
            record["sha256"] != entry->second.digest) return "invalid_archive";
    }
    return {};
}

SaveArchiveResult ExportArchive(std::string_view name, std::string_view engine, const SaveBanks &banks,
                                const fs::path &output, const SaveArchiveSource &source,
                                const SaveArchiveFiles &overlay) {
    name = Trim(name);
    if (name.empty()) return {"missing_name"};
    if (!output.is_absolute()) return {"write_failed"};
    ExportEntries entries;
    uint64_t bytes = 0;
    const auto failure = Collect(banks, source, overlay, entries, bytes);
    if (!failure.empty()) return {failure};
    if (entries.empty()) return {"no_saves"};

    const ArchiveLocale locale;
    std::error_code error;
    if (!locale) return {"write_failed"};
    fs::create_directories(output.parent_path(), error);
    if (error) return {"write_failed"};
    SaveStaging staged(output.parent_path());
    if (!staged.Valid()) return {"write_failed"};
    const auto temporary = staged.File("saves.zip");
    std::unique_ptr<archive, decltype(&archive_write_free)> zip(archive_write_new(), archive_write_free);
    if (!zip || archive_write_set_format_zip(zip.get()) != ARCHIVE_OK ||
        archive_write_set_format_option(zip.get(), "zip", "hdrcharset", "UTF-8") != ARCHIVE_OK ||
        archive_write_set_bytes_per_block(zip.get(), 0) != ARCHIVE_OK ||
        archive_write_open_filename(zip.get(), temporary.c_str()) != ARCHIVE_OK) return {"write_failed"};

    const auto write_error = WriteEntries(zip.get(), entries);
    if (!write_error.empty()) return {write_error};
    auto listed = Json::array();
    for (const auto &[path, entry] : entries) {
        listed.push_back({{"path", path}, {"size", entry.content.size}, {"sha256", entry.content.digest}});
    }
    const auto manifest = Json{
        {"format", "aether-saves"}, {"version", 1}, {"game_name", name}, {"engine", engine},
        {"created_at", DateUTC()}, {"files", std::move(listed)},
    }.dump();
    if (manifest.size() > kMaxManifest || manifest.size() > kMaxTotal - bytes) return {"too_large"};
    if (!StartEntry(zip.get(), std::string(kManifest), manifest.size()) ||
        archive_write_data(zip.get(), manifest.data(), manifest.size()) != static_cast<la_ssize_t>(manifest.size()) ||
        archive_write_finish_entry(zip.get()) != ARCHIVE_OK || archive_write_close(zip.get()) != ARCHIVE_OK) {
        return {"write_failed"};
    }
    const auto length = fs::file_size(temporary, error);
    if (error || length > kMaxTotal) return {error ? "write_failed" : "too_large"};
    if (!Publish(temporary, output)) return {"write_failed"};
    return {{}, entries.size(), bytes};
}

} // namespace

SaveArchiveResult ExportSaveArchive(std::string_view name, std::string_view engine,
                                   const SaveBanks &banks, const fs::path &output) {
    return ExportArchive(name, engine, banks, output, {}, {});
}

SaveArchiveResult ExportSaveArchiveWithSource(std::string_view name, std::string_view engine,
                                             const SaveBanks &banks, const fs::path &output,
                                             const SaveArchiveSource &source) {
    return ExportArchive(name, engine, banks, output, source, {});
}

SaveArchiveResult ExportSaveArchiveWithOverlay(std::string_view name, std::string_view engine,
                                              const SaveBanks &banks, const fs::path &output,
                                              const SaveArchiveFiles &overlay) {
    return ExportArchive(name, engine, banks, output, {}, overlay);
}

namespace {

struct RestoreEntry {
    fs::path source;
    fs::path root;
    std::string relative;
};

struct RestoreStage {
    const SaveStaging &files;
    std::vector<RestoreEntry> entries;
};

SaveArchiveResult ReadSaveArchive(std::string_view name, std::string_view engine,
                                 const SaveBanks &banks, const fs::path &input,
                                 RestoreStage *staging = nullptr) {
    std::error_code error;
    const auto length = fs::file_size(input, error);
    if (error || length < 22 || length > kMaxTotal) return {"invalid_archive"};

    const ArchiveLocale locale;
    if (!locale) return {"invalid_archive"};
    std::unique_ptr<archive, decltype(&archive_read_free)> zip(archive_read_new(), archive_read_free);
    if (!zip || archive_read_support_filter_none(zip.get()) != ARCHIVE_OK ||
        archive_read_support_format_zip_seekable(zip.get()) != ARCHIVE_OK ||
        archive_read_set_format_option(zip.get(), "zip", "hdrcharset", "UTF-8") != ARCHIVE_OK ||
        archive_read_open_filename(zip.get(), input.c_str(), kChunkSize) != ARCHIVE_OK) return {"invalid_archive"};

    std::array<char, kChunkSize> buffer;
    std::map<std::string, SaveFile> entries;
    std::set<std::string> seen;
    std::string manifest;
    uint64_t total = 0;
    archive_entry *entry = nullptr;
    int step;
    while ((step = archive_read_next_header(zip.get(), &entry)) == ARCHIVE_OK) {
        const char *path = archive_entry_pathname_utf8(entry);
        if (!path) path = archive_entry_pathname(entry);
        if (!path || archive_entry_is_encrypted(entry) || archive_entry_hardlink(entry) ||
            !archive_entry_size_is_set(entry) || seen.size() == kMaxFiles * 2 + 1) return {"invalid_archive"};
        const auto type = archive_entry_filetype(entry);
        const auto archive_path = ArchivePath(path);
        auto relative = std::string_view(archive_path);
        const auto size = static_cast<uint64_t>(archive_entry_size(entry));
        if (type == AE_IFDIR && !relative.empty() && relative.back() == '/') relative.remove_suffix(1);
        if (!SafeRelative(relative) || !seen.insert(game_detection::DiskFiles().Lower(relative)).second ||
            size > kMaxFile || size > kMaxTotal - total) return {"invalid_archive"};
        if (type == AE_IFDIR && size == 0) continue;
        if (type != AE_IFREG) return {"invalid_archive"};
        total += size;

        std::ofstream output;
        const bool is_manifest = relative == kManifest;
        if (is_manifest) {
            if (size > kMaxManifest) return {"invalid_archive"};
        } else {
            const auto slash = relative.find('/');
            const auto bank = banks.find(std::string(relative.substr(0, slash)));
            if (slash == relative.npos || bank == banks.end() || entries.size() == kMaxFiles) {
                return {"invalid_archive"};
            }
            const auto file = relative.substr(slash + 1);
            if (!Allowed(bank->second, file) || !SafeTarget(bank->second.root, file)) return {"unsafe_path"};
            if (staging) {
                auto target = staging->files.File(std::to_string(staging->entries.size()));
                output.open(target, std::ios::binary);
                if (!output) return {"write_failed"};
                staging->entries.push_back({std::move(target), bank->second.root, std::string(file)});
            }
        }

        Sha256 hash;
        uint64_t remaining = size;
        la_ssize_t read;
        while ((read = archive_read_data(zip.get(), buffer.data(), buffer.size())) > 0) {
            const auto length_read = static_cast<size_t>(read);
            if (length_read > remaining) return {"invalid_archive"};
            if (is_manifest) {
                manifest.append(buffer.data(), length_read);
            } else {
                if (!hash.Update(buffer.data(), length_read)) return {"invalid_archive"};
                if (staging && !output.write(buffer.data(), read)) return {"write_failed"};
            }
            remaining -= length_read;
        }
        if (read != 0 || remaining != 0) return {"invalid_archive"};
        if (!is_manifest) {
            if (staging) {
                output.close();
                if (!output) return {"write_failed"};
            }
            auto digest = hash.Finish();
            if (digest.empty()) return {"invalid_archive"};
            entries.emplace(relative, SaveFile{size, std::move(digest)});
        }
    }
    if (step != ARCHIVE_EOF || manifest.empty() || archive_read_close(zip.get()) != ARCHIVE_OK) {
        return {"invalid_archive"};
    }
    const auto failure = CheckManifest(manifest, Trim(name), engine, entries);
    if (!failure.empty()) return {failure};
    return {{}, entries.size(), total - manifest.size()};
}

struct AppliedSave {
    fs::path target;
    std::unique_ptr<SaveStaging> stage;
    bool moved_original = false;
    bool installed = false;
};

bool InstallSave(const RestoreEntry &write, std::vector<AppliedSave> &applied) {
    const auto target = write.root / fs::u8path(write.relative);
    if (!SafeTarget(write.root, write.relative)) return false;
    std::error_code error;
    fs::create_directories(target.parent_path(), error);
    if (error) return false;
    auto staging = std::make_unique<SaveStaging>(target.parent_path());
    if (!staging->Valid() ||
        !fs::copy_file(write.source, staging->File("incoming"), fs::copy_options::none, error)) return false;

    const auto status = fs::symlink_status(target, error);
    const bool missing = error == std::errc::no_such_file_or_directory;
    if (!missing && (error || !fs::is_regular_file(status))) return false;
    applied.push_back({target, std::move(staging)});
    auto &change = applied.back();
    if (!missing) {
        if (!Publish(target, change.stage->File("original"))) return false;
        change.moved_original = true;
    }
    change.installed = Publish(change.stage->File("incoming"), target);
    return change.installed;
}

bool RollBack(std::vector<AppliedSave> &applied) {
    bool restored = true;
    for (auto it = applied.rbegin(); it != applied.rend(); ++it) {
        std::error_code error;
        if (it->installed) fs::remove(it->target, error);
        if (it->moved_original && !Publish(it->stage->File("original"), it->target)) {
            it->stage->Retain();
            restored = false;
        }
        if (error) restored = false;
    }
    return restored;
}

} // namespace

SaveArchiveResult VerifySaveArchive(std::string_view name, std::string_view engine,
                                   const SaveBanks &banks, const fs::path &input) {
    return ReadSaveArchive(name, engine, banks, input);
}

SaveArchiveResult RestorePreparedSaveArchive(std::string_view name, std::string_view engine,
                                            const SaveBanks &banks, const fs::path &input, const fs::path &backup,
                                            const std::function<std::string()> &prepare, const fs::path &scratch_root) {
    if (!backup.is_absolute()) return {"write_failed"};
    static std::mutex active_restore;
    const std::lock_guard<std::mutex> lock(active_restore);

    std::error_code error;
    const auto scratch = scratch_root.empty() ? fs::temp_directory_path(error) : scratch_root;
    if (error || !scratch.is_absolute()) return {"write_failed"};
    const SaveStaging staging(scratch);
    if (!staging.Valid()) return {"write_failed"};
    RestoreStage captured{staging, {}};
    auto verified = ReadSaveArchive(name, engine, banks, input, &captured);
    if (!verified) return verified;
    if (prepare) {
        const auto error = prepare();
        if (!error.empty()) return {error};
    }

    // Only after full staging and verification may an existing bank be read
    // for a backup or modified.
    const auto saved = ExportSaveArchive(name, engine, banks, backup);
    if (!saved && saved.error != "no_saves") return saved;
    verified.backed_up = static_cast<bool>(saved);
    std::vector<AppliedSave> applied;
    applied.reserve(captured.entries.size());
    for (const auto &write : captured.entries) {
        if (InstallSave(write, applied)) continue;
        return {RollBack(applied) ? "write_failed" : "rollback_failed", 0, 0, verified.backed_up};
    }
    return verified;
}
SaveArchiveResult RestoreSaveArchive(std::string_view name, std::string_view engine, const SaveBanks &banks,
                                    const fs::path &input, const fs::path &backup) {
    return RestorePreparedSaveArchive(name, engine, banks, input, backup, {});
}

} // namespace aether::native_host
